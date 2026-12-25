'use strict';

const assert = require('node:assert/strict');
const { createHash, randomBytes } = require('node:crypto');
const { once } = require('node:events');
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const { createConsole } = require('../tools/remote-console/server');
const { actions, appRoot, launcherControl } = require('../tools/remote-console/launcher-control');

async function start(server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return 'http://127.0.0.1:' + server.address().port;
}

function stop(server) {
  return new Promise((resolve, reject) => {
    server.close(error => error ? reject(error) : resolve());
    server.closeAllConnections?.();
  });
}

test('launcherControl 私有 kernel-request 严格校验并支持大图片上传', async t => {
  const prior = process.env.LOCALAPPDATA;
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'wg-launcher-control-'));
  process.env.LOCALAPPDATA = temp;
  t.after(() => {
    if (prior === undefined) delete process.env.LOCALAPPDATA;
    else process.env.LOCALAPPDATA = prior;
    fs.rmSync(temp, { recursive: true, force: true });
  });
  assert.equal(actions.has('kernel-request'), false);

  const key = 'A'.repeat(64);
  const received = [];
  const server = net.createServer(socket => {
    const chunks = [];
    socket.on('data', chunk => {
      chunks.push(chunk);
      if (!chunk.includes(10)) return;
      const line = Buffer.concat(chunks).toString('utf8').split('\n', 1)[0];
      const request = JSON.parse(line.slice(65));
      received.push(request);
      const response = request.payload?.method === 'GET'
        ? { ok: true, data: { ok: true } }
        : { ok: true, data: { ok: true, bytes: request.payload?.body?.files?.[0]?.data?.length || 0 } };
      socket.end(JSON.stringify(response));
    });
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => stop(server));
  const id = createHash('sha256').update(appRoot.toUpperCase()).digest('hex').toUpperCase();
  const directory = path.join(temp, 'WhaleGirlRemoteConsole');
  fs.mkdirSync(directory, { recursive: true });
  fs.writeFileSync(path.join(directory, 'launcher-' + id + '.json'),
    JSON.stringify({ port: server.address().port, key }));

  assert.deepEqual(await launcherControl('kernel-request', { method: 'GET', path: '/api/status' }),
    { ok: true, data: { ok: true } });
  assert.deepEqual(await launcherControl('kernel-request', {
    method: 'GET', path: '/api/stickers/image',
    query: { emotion: 'cute', name: 'a.png' },
  }), { ok: true, data: { ok: true } });
  assert.equal(received.length, 2);
  for (const payload of [
    { method: 'GET', path: '/api/config/reset' },
    { method: 'DELETE', path: '/api/status' },
    { method: 'GET', path: '/api/status', body: {} },
    { method: 'GET', path: '/api/status', extra: true },
    { method: 'GET', path: '/api/stickers/image', query: { emotion: 'cute' } },
    { method: 'GET', path: '/api/stickers/image', query: { emotion: 'cute', name: 'a.png', x: 'y' } },
    { method: 'GET', path: '/api/stickers/image', query: { emotion: 'cute', name: 'bad\0name' } },
  ]) {
    await assert.rejects(launcherControl('kernel-request', payload), /不允许/);
  }
  assert.equal(received.length, 2);

  const image = Buffer.alloc(4 * 1024 * 1024).toString('base64');
  const uploaded = await launcherControl('kernel-request', {
    method: 'POST',
    path: '/api/stickers/upload',
    body: { emotion: 'cute', files: [{ name: 'a.png', data: image }] },
  });
  assert.equal(uploaded.ok, true);
  assert.equal(received.at(-1).payload.body.files[0].data, image);
  assert.equal(received.at(-1).payload.path, '/api/stickers/upload');

  await assert.rejects(launcherControl('kernel-request', {
    method: 'POST',
    path: '/api/stickers/upload',
    body: { data: 'x'.repeat(8 * 1024 * 1024) },
  }), /内容过长/);
  assert.equal(received.length, 3);
  for (const action of ['snapshot', 'settings', 'check', 'generate', 'reply', 'ignore']) {
    const request = { method: 'GET', path: '/api/moments/comments/' + action };
    if (action !== 'snapshot') Object.assign(request, { method: 'POST', body: { account: 'test' } });
    assert.ok((await launcherControl('kernel-request', request)).ok);
  }
  await assert.rejects(launcherControl('kernel-request',
    { method: 'POST', path: '/api/moments/complete', body: {} }), /不允许/);
});

test('guided 无显式端口时只经 launcher 代理，写入不回退重放', async t => {
  const token = randomBytes(24).toString('hex');
  let trapHits = 0;
  const trap = http.createServer((req, res) => {
    trapHits++;
    res.writeHead(500, { 'Content-Type': 'application/json' });
    res.end('{"ok":false}');
  });
  await start(trap);
  t.after(() => stop(trap));

  const calls = [];
  let offline = false;
  let postMode = 'success';
  const previewPng = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    'base64');
  let imageReply = {
    ok: true,
    data: { data: previewPng.toString('base64'), bytes: previewPng.length, contentType: 'image/png' },
  };
  const controlLauncher = async (action, payload) => {
    calls.push([action, payload]);
    if (action === 'configuration-read') {
      return { ok: true, data: { ok: true, config: { group: { freeChat: true } } } };
    }
    if (action === 'configuration-save') {
      return { ok: true, data: { ok: true, config: { group: { freeChat: false } } } };
    }
    assert.equal(action, 'kernel-request');
    if (offline && payload.method === 'GET' && ['/api/config', '/api/status'].includes(payload.path)) {
      return { ok: false, code: 'offline', error: '内核未运行。' };
    }
    const key = payload.method + ' ' + payload.path;
    if (key === 'GET /api/status') {
      return { ok: true, data: { ok: true, name: '鲸鲸', version: '4.6.0',
        group: { requireAt: true, freeChat: false }, gateways: [] } };
    }
    if (key === 'GET /api/config') {
      return { ok: true, data: { ok: true, config: { group: { freeChat: false }, sticker: {} } } };
    }
    if (key === 'GET /api/persona/presets') return { ok: true, data: { ok: true, presets: [] } };
    if (key === 'GET /api/persona') return { ok: true, data: { ok: true, persona: {} } };
    if (key === 'GET /api/features') return { ok: true, data: { ok: true, features: [] } };
    if (key === 'POST /api/config') {
      if (postMode === 'disconnect') throw new Error('启动器连接已断开。');
      if (postMode === 'launcher-offline-write') {
        return { ok: true, offline: true, data: { ok: true,
          config: { group: { freeChat: payload.body.patch['group.freeChat'] } } } };
      }
      if (['offline', 'refused', 'local'].includes(postMode)) {
        return { ok: false, code: postMode, error: '内核未运行。' };
      }
      return { ok: true, data: { ok: true, config: { group: { freeChat: payload.body.patch['group.freeChat'] } } } };
    }
    if (key === 'POST /api/stickers/upload') {
      return { ok: true, data: { ok: true, uploaded: payload.body.files.length } };
    }
    if (key === 'GET /api/stickers/image') return imageReply;
    return { ok: false, code: 'rejected', error: 'unexpected' };
  };
  const consoleServer = createConsole({
    token, whalePort: trap.address().port, managedOffline: true, kernelViaLauncher: true,
    discoverWhalePort: true, controlLauncher,
  });
  const base = await start(consoleServer);
  t.after(() => stop(consoleServer));
  const auth = { Authorization: 'Bearer ' + token };
  const post = (url, body) => fetch(base + url, {
    method: 'POST', headers: { ...auth, 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  });

  const status = await fetch(base + '/console/status', { headers: auth });
  assert.equal(status.status, 200);
  assert.equal((await status.json()).kernel.name, '鲸鲸');
  assert.equal(trapHits, 0);
  assert.ok(calls.some(([action, payload]) => action === 'kernel-request' &&
    payload.method === 'GET' && payload.path === '/api/status'));

  const beforeControl = calls.length;
  assert.equal((await post('/console/control', { action: 'kernel-request' })).status, 400);
  assert.equal(calls.length, beforeControl);

  const saved = await post('/console/setting', { key: 'freeChat', value: true });
  assert.equal(saved.status, 200);
  assert.equal((await saved.json()).saved, true);
  assert.ok(calls.some(([action, payload]) => action === 'kernel-request' &&
    payload.method === 'POST' && payload.path === '/api/config' &&
    payload.body.patch['group.freeChat'] === true));

  const image = Buffer.alloc(4 * 1024 * 1024).toString('base64');
  const upload = await post('/console/sticker-upload', {
    emotion: 'cute', file: { name: 'a.png', data: image },
  });
  assert.equal(upload.status, 200);
  assert.ok(calls.some(([action, payload]) => action === 'kernel-request' &&
    payload.path === '/api/stickers/upload' && payload.body.files[0].data === image));
  assert.equal(trapHits, 0);

  const preview = await post('/console/sticker-image', { emotion: 'cute', name: 'a.png' });
  assert.equal(preview.status, 200);
  assert.equal(preview.headers.get('content-type'), 'image/png');
  assert.deepEqual(Buffer.from(await preview.arrayBuffer()), previewPng);
  assert.ok(calls.some(([action, payload]) => action === 'kernel-request' &&
    payload.method === 'GET' && payload.path === '/api/stickers/image' &&
    payload.query.emotion === 'cute' && payload.query.name === 'a.png'));
  assert.equal(trapHits, 0);

  imageReply = { ok: false, code: 'too_large', error: '图片超过手机预览上限。' };
  assert.equal((await post('/console/sticker-image', { emotion: 'cute', name: 'a.png' })).status, 413);
  imageReply = {
    ok: true,
    data: { data: Buffer.from('not an image').toString('base64'), bytes: 12, contentType: 'image/png' },
  };
  assert.equal((await post('/console/sticker-image', { emotion: 'cute', name: 'a.png' })).status, 404);
  imageReply = {
    ok: true,
    data: { data: 'AAAA', bytes: 8 * 1024 * 1024 + 1, contentType: 'image/png' },
  };
  assert.equal((await post('/console/sticker-image', { emotion: 'cute', name: 'a.png' })).status, 413);
  imageReply = {
    ok: true,
    data: { data: previewPng.toString('base64'), bytes: previewPng.length, contentType: 'image/png' },
  };

  offline = true;
  const beforeRead = calls.filter(([action, payload]) => action === 'kernel-request' &&
    payload.method === 'GET' && payload.path === '/api/config').length;
  const offlineRead = await fetch(base + '/console/settings', { headers: auth });
  assert.equal(offlineRead.status, 200);
  assert.equal(calls.filter(([action, payload]) => action === 'kernel-request' &&
    payload.method === 'GET' && payload.path === '/api/config').length, beforeRead + 1);
  assert.ok(calls.some(([action, payload]) => action === 'configuration-read' &&
    payload.path === '/api/config'));

  const configPosts = () => calls.filter(([action, payload]) => action === 'kernel-request' &&
    payload.method === 'POST' && payload.path === '/api/config').length;
  for (const mode of ['offline', 'refused', 'local', 'disconnect']) {
    postMode = mode;
    const before = configPosts();
    const response = await post('/console/setting', { key: 'freeChat', value: false });
    assert.equal(response.status, 503, mode);
    assert.equal(configPosts(), before + 1, mode);
    assert.equal(calls.filter(([action]) => action === 'configuration-save').length, 0, mode);
  }

  postMode = 'launcher-offline-write';
  const beforeOfflineWrite = configPosts();
  const offlineWrite = await post('/console/setting', { key: 'freeChat', value: false });
  assert.equal(offlineWrite.status, 200);
  assert.equal(configPosts(), beforeOfflineWrite + 1);
  assert.equal(calls.filter(([action]) => action === 'configuration-save').length, 0);
  assert.equal(trapHits, 0);
});
