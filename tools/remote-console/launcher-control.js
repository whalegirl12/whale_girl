'use strict';

const { createHash } = require('node:crypto');
const { readFile } = require('node:fs/promises');
const { existsSync } = require('node:fs');
const { createConnection } = require('node:net');
const path = require('node:path');

const parent = path.resolve(__dirname, '..');
const appRoot = path.basename(parent) === 'tools' && existsSync(path.join(parent, '..', 'launcher', 'WhaleLauncher.csproj'))
  ? path.dirname(parent) : parent;

// host-* 是手机端「主机」卡片用的本机状态与电源动作；不登记就会被 launcherControl 拦成「未知操作」。
const actions = new Set(['start', 'stop', 'restart', 'restart-bridge', 'restart-wechat', 'diagnostics',
  'host-state', 'host-keep-awake', 'host-wake-display', 'host-display-off', 'host-config']);
const configurationActions = new Set(['configuration-read', 'configuration-save']);
const featureActions = new Set(['voice-read', 'voice-toggle', 'voice-save', 'voice-check-key', 'voice-catalog',
  'voice-test', 'voice-test-status', 'voice-install-driver', 'sticker-open', 'sticker-open-collected', 'moments-open-pictures',
  'appearance-read', 'appearance-save',
  'market-read', 'market-install', 'market-enabled', 'market-remove']);
const privateActions = new Set(['kernel-request']);
const kernelGetPaths = new Set([
  '/api/status', '/api/features', '/api/persona', '/api/persona/presets', '/api/config', '/api/settings',
  '/api/wechat/accounts', '/api/wechat/contacts', '/api/reminders', '/api/diary', '/api/moments/settings',
  '/api/moments/publish-settings', '/api/moments/latest',
  '/api/moments/comments/snapshot', '/api/stickers/status',
]);
const kernelPostPaths = new Set([
  '/api/config', '/api/features', '/api/persona', '/api/persona/preset', '/api/persona/preset/save',
  '/api/persona/preset/rename', '/api/persona/preset/delete', '/api/settings',
  '/api/wechat/accounts/refresh', '/api/wechat/account', '/api/reminders/cancel', '/api/diary/generate',
  '/api/moments/settings', '/api/moments/publish-settings', '/api/moments/publish-test',
  '/api/moments/read', '/api/moments/action',
  '/api/moments/comments/settings',
  '/api/moments/comments/check',
  '/api/moments/comments/generate',
  '/api/moments/comments/reply',
  '/api/moments/comments/ignore', '/api/stickers/upload',
  '/api/stickers/test', '/api/stickers/category', '/api/stickers/delete', '/api/stickers/import-presets',
]);
const kernelRequestMaxBytes = 8 * 1024 * 1024;
const defaultRequestMaxBytes = 150 * 1024;
const kernelResponseMaxBytes = 16 * 1024 * 1024;
const defaultResponseMaxBytes = 512 * 1024;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const stickerField = (value, max) => typeof value === 'string' && value.length > 0 &&
  value.length <= max && !/[\x00-\x1f]/.test(value);

function allowedKernelRequest(payload) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) return false;
  if (Object.keys(payload).some(key => !['method', 'path', 'body', 'query'].includes(key))) return false;
  const { method, path: requestPath, body } = payload;
  if ((method !== 'GET' && method !== 'POST') || typeof requestPath !== 'string' ||
      requestPath.length > 2048 || requestPath.includes('\\') || requestPath.includes('\0') ||
      requestPath.includes('#') || requestPath.includes('//') || requestPath.includes('%') ||
      !requestPath.startsWith('/api/')) return false;
  if (method === 'GET') {
    if (Object.prototype.hasOwnProperty.call(payload, 'body')) return false;
    if (requestPath === '/api/stickers/image') {
      const query = payload.query;
      if (!query || typeof query !== 'object' || Array.isArray(query)) return false;
      const keys = Object.keys(query);
      if (keys.length !== 2 || !keys.includes('emotion') || !keys.includes('name')) return false;
      return stickerField(query.emotion, 80) && stickerField(query.name, 420);
    }
    if (requestPath === '/api/wechat/contacts') {
      const query = payload.query;
      if (!query || typeof query !== 'object' || Array.isArray(query)) return false;
      const keys = Object.keys(query);
      return keys.length === 2 && keys.includes('q') && keys.includes('type') &&
        typeof query.q === 'string' && query.q.length <= 80 && !/[\x00-\x1f]/.test(query.q) && query.type === 'user';
    }
    if (Object.prototype.hasOwnProperty.call(payload, 'query')) return false;
    if (kernelGetPaths.has(requestPath)) return true;
    if (requestPath.startsWith('/api/moments/result?id=')) {
      const value = requestPath.slice('/api/moments/result?id='.length);
      return uuid.test(value);
    }
    return false;
  }
  if (Object.prototype.hasOwnProperty.call(payload, 'query')) return false;
  if (!kernelPostPaths.has(requestPath) || !body || typeof body !== 'object' || Array.isArray(body)) return false;
  return true;
}

async function launcherControl(action, payload) {
  if (!actions.has(action) && !configurationActions.has(action) && !featureActions.has(action)
      && !privateActions.has(action)) throw new Error('未知操作。');
  if (privateActions.has(action) && !allowedKernelRequest(payload)) throw new Error('这个内核操作不允许。');
  const root = appRoot.toUpperCase();
  const id = createHash('sha256').update(root).digest('hex').toUpperCase();
  const file = path.join(process.env.LOCALAPPDATA, 'WhaleGirlRemoteConsole', 'launcher-' + id + '.json');
  let target;
  try {
    target = JSON.parse(await readFile(file, 'utf8'));
    if (!/^[A-F0-9]{64}$/.test(target.key) || !Number.isInteger(target.port) ||
        target.port <= 0 || target.port > 65535) throw new Error();
  } catch {
    throw new Error('请在电脑上打开新版鲸鲸启动器。');
  }
  const message = Buffer.from(target.key + ' ' + JSON.stringify({ action, payload }) + '\n', 'utf8');
  if (message.length > (privateActions.has(action) ? kernelRequestMaxBytes : defaultRequestMaxBytes)) {
    throw new Error('启动器操作内容过长。');
  }
  const responseLimit = privateActions.has(action) ? kernelResponseMaxBytes : defaultResponseMaxBytes;
  return new Promise((resolve, reject) => {
    const socket = createConnection({ host: '127.0.0.1', port: target.port });
    const chunks = [];
    let size = 0;
    const timeout = setTimeout(() => socket.destroy(new Error('启动器操作超时，请刷新诊断。')), 40000);
    socket.on('connect', () => socket.write(message));
    socket.on('data', chunk => {
      size += chunk.length;
      if (size > responseLimit) socket.destroy(new Error('启动器返回内容过长。'));
      else chunks.push(chunk);
    });
    socket.on('end', () => {
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
      catch { reject(new Error('启动器返回的结果无法读取。')); }
    });
    socket.on('error', error => reject(error.code
      ? new Error('无法连接电脑上的鲸鲸启动器，请确认它已打开。') : error));
    socket.on('close', () => clearTimeout(timeout));
  });
}

module.exports = { actions, appRoot, launcherControl };
