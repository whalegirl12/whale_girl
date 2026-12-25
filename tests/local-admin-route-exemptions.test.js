'use strict';

/**
 * M-12 契约回归：本机管理路由的直调豁免清单。
 *
 * 下面这些路由有意不经 runtime.capabilities.invokeHost()，而是直调本机服务/存储/磁盘：
 *   care/sent、memory/chats*、moments/comments* 与 auto-comment*、reminders list/cancel、stickers 管理动作。
 * 这里不启动完整内核，用最小 runtime 证明：
 *   1) 这些正向路径在「没有可用 capabilities」时照常工作（不依赖 host 准入/统计）；
 *   2) 豁免不等于无鉴权：非回环、缺桥接 token、缺确认、处理中冲突等边界仍然拒绝；
 *   3) 文档豁免清单与各路由文件里的注释指针存在，防止清单和代码漂移。
 * 其余仍走宿主能力的 reminders create/due/ack 等路径也在 reminders 用例里顺带固定。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Readable } = require('node:stream');

const ROOT = path.resolve(__dirname, '..');

function captureRoutes(register) {
  const routes = {};
  const patterns = [];
  register({
    get: (p, f) => { routes['GET ' + p] = f; },
    post: (p, f) => { routes['POST ' + p] = f; },
    pattern: (re, f) => { patterns.push({ re, f }); },
  });
  return { routes, patterns };
}

function requestFor(method, url, { body, ip = '127.0.0.1', headers = {} } = {}) {
  const req = Readable.from(body === undefined ? [] : [Buffer.from(JSON.stringify(body))]);
  Object.assign(req, {
    method, url,
    socket: { remoteAddress: ip },
    headers: { host: 'localhost', 'content-type': 'application/json', ...headers },
  });
  return req;
}

async function invoke(handler, runtime, method, url, opts = {}) {
  const req = requestFor(method, url, opts);
  const res = {
    writeHead(status) { this.status = status; },
    end(raw) {
      this.raw = raw;
      try { this.body = JSON.parse(raw); } catch { this.body = raw; }
    },
  };
  const parsed = new URL(url, 'http://localhost');
  await handler(runtime, req, res, { url: parsed, pathname: parsed.pathname, method });
  return { status: res.status, ...res.body };
}

function unusedCapabilities(onCall) {
  return { invokeHost: (...args) => { onCall(); throw new Error('该本机管理豁免路径不应调用 capabilities.invokeHost'); } };
}

test('care /api/care/sent：作为本机桥接回报直写 store，不依赖 capabilities，仍要求桥接 token 与回环', async () => {
  const { routes } = captureRoutes(require('../src/http/routes/care'));
  const handler = routes['POST /api/care/sent'];
  const sessions = new Map();
  const store = {
    ensureSession(key) { if (!sessions.has(key)) sessions.set(key, { messages: [], ids: new Set() }); },
    isDuplicate(key, msgId) { return sessions.get(key)?.ids.has(msgId) === true; },
    appendMessage(key, msg) {
      const session = sessions.get(key);
      session.messages.push(msg);
      if (msg.msgId) session.ids.add(msg.msgId);
    },
  };
  let capabilityCalls = 0;
  const headers = { 'x-bot-token': 'bridge-secret' };
  const runtime = {
    gateways: new Map([['wechat', { verifyToken: req => req.headers['x-bot-token'] === 'bridge-secret' }]]),
    store,
    config: { persona: { name: '鲸鲸' } },
    capabilities: unusedCapabilities(() => { capabilityCalls += 1; }),
    logger: { info() {}, warn() {}, debug() {} },
  };

  const denied = await invoke(handler, runtime, 'POST', '/api/care/sent', { body: { chat: 'wxid_peer', text: '晚安' } });
  assert.equal(denied.status, 403);
  const remote = await invoke(handler, runtime, 'POST', '/api/care/sent',
    { body: { chat: 'wxid_peer', text: '晚安' }, headers, ip: '192.0.2.9' });
  assert.equal(remote.status, 403, '带对 token 的非回环来源也必须拒绝');
  const invalid = await invoke(handler, runtime, 'POST', '/api/care/sent',
    { body: { chat: '', text: '晚安' }, headers });
  assert.equal(invalid.status, 400);

  const ok = await invoke(handler, runtime, 'POST', '/api/care/sent',
    { body: { chat: 'wxid_peer', text: '晚安', id: 'care-1' }, headers });
  assert.equal(ok.status, 200);
  assert.equal(capabilityCalls, 0, 'care/sent 是文档列明的直调豁免，不应经过 host 能力');
  const session = sessions.get('wechat:u:wxid_peer');
  assert.equal(session.messages.length, 1);
  assert.equal(session.messages[0].role, 'assistant');
  assert.equal(session.messages[0].text, '晚安');
  assert.equal(session.messages[0].msgId, 'care:care-1');

  const duplicate = await invoke(handler, runtime, 'POST', '/api/care/sent',
    { body: { chat: 'wxid_peer', text: '晚安', id: 'care-1' }, headers });
  assert.equal(duplicate.status, 200);
  assert.equal(duplicate.duplicate, true);
  assert.equal(session.messages.length, 1, '同一回执 id 重放不得重复写入');

  const group = await invoke(handler, runtime, 'POST', '/api/care/sent',
    { body: { chat: 'room@chatroom', text: '早上好', group: true }, headers });
  assert.equal(group.status, 200);
  assert.equal(sessions.get('wechat:g:room@chatroom').messages.length, 1);
  assert.equal(sessions.has('wechat:u:room@chatroom'), false);
});

test('memory 本机会话管理：列表/清空直调 store，不改走 capabilities，边界 403/400/409/404 保持', async () => {
  const { routes } = captureRoutes(require('../src/http/routes/memory'));
  const chat = {
    chatId: 'wechat:u:a', title: '阿', chatType: 'private', platform: 'wechat',
    messages: [{}], people: new Map(), lastActiveAt: 5,
  };
  const chats = new Map([[chat.chatId, chat]]);
  let resets = 0;
  let capabilityCalls = 0;
  const runtime = {
    store: { chatStore: { chats }, resetSession(key) { resets += 1; return chats.delete(key); } },
    bot: { _handleChains: new Map() },
    capabilities: unusedCapabilities(() => { capabilityCalls += 1; }),
    logger: { info() {}, warn() {}, error() {} },
  };
  const list = routes['GET /api/memory/chats'];
  const reset = routes['POST /api/memory/chats/reset'];

  const listed = await invoke(list, runtime, 'GET', '/api/memory/chats');
  assert.equal(listed.status, 200);
  assert.deepEqual(listed.chats, [{
    key: 'wechat:u:a', title: '阿', chatType: 'private', platform: 'wechat',
    messageCount: 1, peopleCount: 0, lastActiveAt: 5,
  }]);
  assert.equal((await invoke(list, runtime, 'GET', '/api/memory/chats', { ip: '192.0.2.9' })).status, 403);

  const noConfirm = await invoke(reset, runtime, 'POST', '/api/memory/chats/reset', { body: { key: chat.chatId } });
  assert.equal(noConfirm.status, 400);
  assert.equal(resets, 0);
  runtime.bot._handleChains.set(chat.chatId, Promise.resolve());
  const busy = await invoke(reset, runtime, 'POST', '/api/memory/chats/reset', { body: { key: chat.chatId, confirm: true } });
  assert.equal(busy.status, 409);
  assert.equal(resets, 0, '处理中的会话不得清空');
  runtime.bot._handleChains.delete(chat.chatId);

  const cleared = await invoke(reset, runtime, 'POST', '/api/memory/chats/reset', { body: { key: chat.chatId, confirm: true } });
  assert.equal(cleared.status, 200);
  assert.equal(resets, 1);
  assert.equal(chats.has(chat.chatId), false);
  assert.equal(capabilityCalls, 0, 'memory 列表/清空是文档列明的本机直调豁免');
  const again = await invoke(reset, runtime, 'POST', '/api/memory/chats/reset', { body: { key: chat.chatId, confirm: true } });
  assert.equal(again.status, 404);
});

test('moments 评论与自动评论管理：仅本机、直调服务且不触碰 capabilities', async () => {
  const { routes } = captureRoutes(require('../src/http/routes/moments'));
  const commands = [];
  let capabilityCalls = 0;
  const runtime = {
    momentComments: {
      snapshot: () => ({ account: 'acct', revision: 7, pending: [{ id: 'c1' }], settings: { enabled: true }, history: [{ id: 'h1' }] }),
      command: (action, body) => { commands.push([action, body]); return { ok: true, action }; },
    },
    momentAutoComment: {
      settings: () => ({ enabled: true, targets: ['wxid-a'] }),
      status: () => ({ enabled: true, lastRunAt: 0 }),
      preview: async () => ({ ok: true, drafts: [{ id: 'd1' }] }),
    },
    gateways: new Map([['wechat', { verifyToken: () => false }]]),
    capabilities: unusedCapabilities(() => { capabilityCalls += 1; }),
    logger: { info() {}, warn() {}, error() {} },
  };

  const snap = await invoke(routes['GET /api/moments/comments/snapshot'], runtime, 'GET', '/api/moments/comments/snapshot');
  assert.equal(snap.status, 200);
  assert.equal(snap.account, 'acct');
  assert.deepEqual(snap.pending, [{ id: 'c1' }]);
  const history = await invoke(routes['GET /api/moments/comments/history'], runtime, 'GET', '/api/moments/comments/history');
  assert.deepEqual(history, { status: 200, ok: true, account: 'acct', revision: 7, history: [{ id: 'h1' }] });
  for (const [url, handler] of [
    ['/api/moments/comments/snapshot', routes['GET /api/moments/comments/snapshot']],
    ['/api/moments/auto-comment', routes['GET /api/moments/auto-comment']],
  ]) {
    await assert.rejects(async () => {
      const req = requestFor('GET', url, { ip: '192.0.2.9' });
      const res = { writeHead() {}, end() {} };
      await handler(runtime, req, res, { url: new URL(url, 'http://localhost'), pathname: url });
    }, { statusCode: 403 }, url + ' 非回环必须拒绝');
  }

  const saved = await invoke(routes['POST /api/moments/comments/settings'], runtime, 'POST', '/api/moments/comments/settings',
    { body: { enabled: false } });
  assert.equal(saved.status, 200);
  assert.deepEqual(commands, [['settings', { enabled: false }]], '评论动作原样交给本机评论服务');
  const auto = await invoke(routes['GET /api/moments/auto-comment'], runtime, 'GET', '/api/moments/auto-comment');
  assert.deepEqual(auto, { status: 200, ok: true, settings: { enabled: true, targets: ['wxid-a'] }, status: { enabled: true, lastRunAt: 0 } });
  const preview = await invoke(routes['POST /api/moments/auto-comment/preview'], runtime, 'POST', '/api/moments/auto-comment/preview', { body: {} });
  assert.deepEqual(preview, { status: 200, ok: true, drafts: [{ id: 'd1' }] });
  assert.equal(capabilityCalls, 0, '评论/自动评论是文档列明的本机直调豁免');
});

test('reminders：列表投影与取消直调服务（响应形状兼容），创建/规则/到期仍走宿主能力', async () => {
  const { patterns } = captureRoutes(require('../src/http/routes/reminders'));
  assert.equal(patterns.length, 1);
  const handler = patterns[0].f;
  const hostCalls = [];
  const runtime = {
    reminders: {
      list: () => [{ id: 'r1', wxid: 'wxid_a', name: '阿', text: '喝水', attempts: 0, error: '' }],
      cancel: (id) => id === 'r1'
        ? { ok: true, item: { id: 'r1', status: 'cancelled' } }
        : { ok: false, statusCode: 404, error: '没有这条提醒' },
    },
    capabilities: {
      invokeHost: async (name, input) => {
        hostCalls.push([name, input]);
        if (name === 'reminders.rules@1') return { rules: { enabled: true } };
        if (name === 'reminders.create@1') return { id: 'r2', dueAt: 123, status: 'pending' };
        return { items: [] };
      },
    },
    gateways: new Map([['wechat', { verifyToken: () => false }]]),
    logger: { info() {}, warn() {}, error() {} },
  };
  const call = (method, pathName, opts = {}) => invoke(handler, runtime, method, pathName, { ...opts });

  const list = await call('GET', '/api/reminders');
  assert.equal(list.status, 200);
  assert.equal(list.items[0].wxid, 'wxid_a', '启动器列表投影来自服务层，包含界面字段');
  assert.deepEqual(list.rules, { enabled: true });
  assert.deepEqual(hostCalls, [['reminders.rules@1', {}]], '规则投影仍走宿主能力');

  hostCalls.length = 0;
  const cancelled = await call('POST', '/api/reminders/cancel', { body: { id: 'r1' } });
  assert.deepEqual(cancelled, { status: 200, ok: true, item: { id: 'r1', status: 'cancelled' } });
  assert.deepEqual(hostCalls, [], '取消保留整条 item 响应形状，有意不走 reminders.cancel@1');
  const missing = await call('POST', '/api/reminders/cancel', { body: { id: 'nope' } });
  assert.equal(missing.status, 404);
  assert.equal(missing.ok, false);
  assert.equal(missing.error, '没有这条提醒');

  hostCalls.length = 0;
  const created = await call('POST', '/api/reminders/create', { body: { chatId: 'wxid_a', text: 'hi', at: 123, chatType: 'private' } });
  assert.deepEqual(created, { status: 200, ok: true, item: { id: 'r2', dueAt: 123, status: 'pending' } });
  assert.deepEqual(hostCalls, [['reminders.create@1', { chatId: 'wxid_a', text: 'hi', at: 123, chatType: 'private' }]],
    '创建仍走 reminders.create@1');

  assert.equal((await call('GET', '/api/reminders/due')).status, 403, '桥接专用路由仍需桥接 token');
  assert.equal((await call('GET', '/api/reminders', { ip: '192.0.2.9' })).status, 403, '提醒接口仅限本机');
});

test('豁免清单与路由源码注释保持一致（文档是契约入口）', () => {
  const doc = fs.readFileSync(path.join(ROOT, 'docs', '统一调度规范.md'), 'utf8');
  assert.match(doc, /## 本机管理路由的直调豁免清单/);
  for (const file of [
    'src/http/routes/care.js',
    'src/http/routes/memory.js',
    'src/http/routes/moments.js',
    'src/http/routes/reminders.js',
    'src/http/routes/stickers.js',
  ]) {
    assert.ok(doc.includes(file), '豁免清单缺少 ' + file);
    const source = fs.readFileSync(path.join(ROOT, file), 'utf8');
    assert.ok(source.includes('本机管理路由的直调豁免清单'), file + ' 缺少指向豁免清单的注释');
  }
});
