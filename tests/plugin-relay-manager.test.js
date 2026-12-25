'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const { EventEmitter } = require('node:events');
const { Readable } = require('node:stream');
const { PluginRelayManager, relayTarget } = require('../src/services/pluginRelayManager');

const plugin = {
  id: 'xmding', packageHash: 'hash', epoch: 'epoch', authRevision: 'auth',
  calls: ['relay.start@1', 'relay.status@1', 'relay.stop@1'],
};

function listen(server) {
  return new Promise(resolve => server.listen(0, '127.0.0.1', () => resolve(server.address().port)));
}

function request(port, path, { method = 'GET', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({
      hostname: '127.0.0.1', port, path, method, headers,
    }, res => {
      const chunks = [];
      res.on('data', chunk => chunks.push(chunk));
      res.on('end', () => resolve({
        status: res.statusCode,
        headers: res.headers,
        body: Buffer.concat(chunks).toString('utf8'),
      }));
    });
    req.on('error', reject);
    req.end(body);
  });
}

function ipcRuntime(handler, extra = {}) {
  const calls = [];
  const payloads = [];
  const pluginIpcRequest = (options, responseCallback) => {
    calls.push(options);
    const upstream = new EventEmitter();
    upstream.end = payload => {
      const body = Buffer.from(payload || []);
      payloads.push(body);
      handler({ upstream, options, responseCallback, body });
    };
    upstream.destroy = error => {
      upstream.destroyedError = error;
      if (error) upstream.emit('error', error);
    };
    return upstream;
  };
  return {
    calls,
    payloads,
    runtime: {
      pluginApiUrl: '',
      pluginIpcRequest,
      gateways: { get: () => ({ options: { inboundToken: 'bridge-token' } }) },
      plugins: { isApproved: () => true },
      ...extra,
    },
  };
}

test('受管转发只接受固定环回 origin 和 /api 路径', () => {
  assert.deepEqual(relayTarget('http://127.0.0.1:8787', '/api/status?x=1'),
    { hostname: '127.0.0.1', port: '8787', path: '/api/status?x=1' });
  for (const base of ['http://10.0.0.1:8787', 'https://127.0.0.1:8787', 'http://user@127.0.0.1:8787',
    'http://127.0.0.1:8787/admin']) {
    assert.throws(() => relayTarget(base, '/api/status'), /plugin_relay_upstream_invalid/);
  }
  for (const requestUrl of ['/status', '//evil.example/api/status', '/api/%5cevil']) {
    assert.throws(() => relayTarget('http://127.0.0.1:8787', requestUrl), /plugin_relay_path_invalid/);
  }
});

test('受管转发绑定端口、校验 bridge token、只转发 /api 并在撤权后关闭', async t => {
  let approved = true;
  const upstream = http.createServer((req, res) => {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ ok: true, path: req.url, token: req.headers['x-bot-token'] }));
  });
  const upstreamPort = await listen(upstream);
  const plugins = { isApproved: () => approved };
  const runtime = {
    pluginApiUrl: `http://127.0.0.1:${upstreamPort}`,
    pluginIpcRequest: () => { throw new Error('显式 HTTP 模式不应调用 IPC'); },
    gateways: { get: () => ({ options: { inboundToken: 'bridge-token' } }) },
    plugins,
  };
  const manager = new PluginRelayManager(runtime);
  t.after(async () => {
    await manager.stopAll();
    await new Promise(resolve => upstream.close(resolve));
  });

  const started = await manager.start({ bind: '127.0.0.1', port: 0 }, plugin);
  assert.equal(started.listening, true);
  assert.ok(started.port > 0);
  const base = `http://127.0.0.1:${started.port}`;
  assert.deepEqual(await (await fetch(base + '/healthz')).json(), {
    ok: true, plugin: 'xmding', listening: true, bind: '127.0.0.1', port: started.port,
  });
  assert.equal((await fetch(base + '/api/status')).status, 401);
  assert.equal((await fetch(base + '/not-api', { headers: { 'x-bot-token': 'bridge-token' } })).status, 404);
  const proxied = await (await fetch(base + '/api/status?x=1', {
    headers: { 'x-bot-token': 'bridge-token' },
  })).json();
  assert.deepEqual(proxied, { ok: true, path: '/api/status?x=1', token: 'bridge-token' });
  assert.deepEqual(await manager.status(plugin), started);

  approved = false;
  manager.reconcile();
  await new Promise(resolve => setTimeout(resolve, 20));
  await assert.rejects(fetch(base + '/healthz'), /fetch failed/);
});

test('桌面 IPC 模式只传最小选项、保留转发头且不携带桌面密钥', async t => {
  const { calls, payloads, runtime } = ipcRuntime(({ responseCallback, body }) => {
    const response = Readable.from([Buffer.from(JSON.stringify({ ok: true, echoed: body.length }))]);
    response.statusCode = 201;
    response.headers = { 'content-type': 'application/json', 'x-internal': 'drop' };
    responseCallback(response);
  });
  const manager = new PluginRelayManager(runtime);
  t.after(() => manager.stopAll());

  const started = await manager.start({ bind: '127.0.0.1', port: 0 }, plugin);
  const payload = '{"value":1}';
  const res = await request(started.port, '/api/status?x=1', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-bot-token': 'bridge-token',
      'x-whale-desktop-key': 'must-not-forward',
      'x-whale-desktop-pipe': 'must-not-forward',
      host: 'untrusted.invalid',
    },
    body: payload,
  });

  assert.equal(res.status, 201);
  assert.equal(res.headers['content-type'], 'application/json');
  assert.equal(res.headers['x-internal'], undefined);
  assert.deepEqual(JSON.parse(res.body), { ok: true, echoed: Buffer.byteLength(payload) });
  assert.equal(calls.length, 1);
  assert.deepEqual(Object.keys(calls[0]).sort(), ['headers', 'method', 'path', 'timeout']);
  assert.deepEqual(calls[0], {
    method: 'POST',
    path: '/api/status?x=1',
    timeout: 20000,
    headers: {
      'content-type': 'application/json',
      'content-length': Buffer.byteLength(payload),
      'x-bot-token': 'bridge-token',
      'x-whale-plugin-relay': 'xmding',
    },
  });
  assert.equal(payloads.length, 1);
  assert.equal(payloads[0].toString('utf8'), payload);
});

test('桌面 IPC 上游失败只返回一次 502，不重放已写请求', async t => {
  const { calls, runtime } = ipcRuntime(({ upstream }) => {
    upstream.emit('error', Object.assign(new Error('pipe closed'), { code: 'EPIPE' }));
  });
  const manager = new PluginRelayManager(runtime);
  t.after(() => manager.stopAll());

  const started = await manager.start({ bind: '127.0.0.1', port: 0 }, plugin);
  const res = await request(started.port, '/api/status', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-bot-token': 'bridge-token' },
    body: '{"value":1}',
  });

  assert.equal(res.status, 502);
  assert.deepEqual(JSON.parse(res.body), { ok: false, error: 'upstream_unavailable' });
  assert.equal(calls.length, 1);
});

test('桌面 IPC 非法路径在读取正文前拒绝，且无上游时仍返回 host_not_ready', async t => {
  const { calls, runtime } = ipcRuntime(() => {
    throw new Error('非法路径不应进入 IPC 上游');
  });
  const manager = new PluginRelayManager(runtime);
  t.after(() => manager.stopAll());
  const started = await manager.start({ bind: '127.0.0.1', port: 0 }, plugin);

  const invalid = await request(started.port, '/api/%5cevil', {
    headers: { 'x-bot-token': 'bridge-token' },
  });
  assert.equal(invalid.status, 400);
  assert.deepEqual(JSON.parse(invalid.body), { ok: false, error: 'plugin_relay_path_invalid' });
  assert.equal(calls.length, 0);

  const missing = new PluginRelayManager({
    pluginApiUrl: '',
    gateways: runtime.gateways,
    plugins: runtime.plugins,
  });
  t.after(() => missing.stopAll());
  const missingStarted = await missing.start({ bind: '127.0.0.1', port: 0 }, plugin);
  const unavailable = await request(missingStarted.port, '/api/status', {
    headers: { 'x-bot-token': 'bridge-token' },
  });
  assert.equal(unavailable.status, 503);
  assert.deepEqual(JSON.parse(unavailable.body), { ok: false, error: 'host_not_ready' });
});


test('R29 stopAll waits for pending listener close and is shared', async () => {
  const manager = new PluginRelayManager({ plugins: { isApproved: () => true }, logger: { warn() {} } });
  let finishClose;
  const entry = {
    pluginId: 'pending-close', pluginCall: 'relay.start@1', sockets: new Set(),
    server: { listening: true, close(callback) { finishClose = callback; } },
  };
  manager.servers.set(entry.pluginId, entry);
  const first = manager.stopAll();
  const second = manager.stopAll();
  assert.strictEqual(first, second);
  let settled = false;
  first.then(() => { settled = true; });
  await Promise.resolve();
  await Promise.resolve();
  assert.equal(settled, false);
  finishClose();
  await first;
  assert.equal(settled, true);
  assert.equal(manager.servers.size, 0);
});

test('R29 stopAll reports close callback errors after attempting every listener', async () => {
  const manager = new PluginRelayManager({ plugins: { isApproved: () => true }, logger: { warn() {} } });
  const closed = [];
  for (const [id, code] of [['bad', 'EIO'], ['good', '']]) manager.servers.set(id, {
    pluginId: id, sockets: new Set(), server: { listening: true, close(callback) {
      closed.push(id);
      callback(code ? Object.assign(new Error(code), { code }) : undefined);
    } },
  });
  await assert.rejects(manager.stopAll(), error => {
    assert.ok(error.errors.some(item => item.code === 'EIO'));
    return true;
  });
  assert.deepEqual(closed.sort(), ['bad', 'good']);
});


test('R29 start racing stopAll closes the late listener and rejects its start', async t => {
  const { EventEmitter } = require('node:events');
  const manager = new PluginRelayManager({ plugins: { isApproved: () => true }, logger: { warn() {} } });
  t.after(() => manager.stopAll());
  const server = new EventEmitter();
  server.listening = false;
  server.listen = () => {};
  server.address = () => ({ port: 43123 });
  server.close = callback => {
    server.listening = false;
    setImmediate(() => callback());
  };
  t.mock.method(http, 'createServer', () => server);
  const starting = manager.start({ bind: '127.0.0.1', port: 0 }, plugin);
  const stopping = manager.stopAll();
  server.listening = true;
  server.emit('listening');
  await assert.rejects(starting, { code: 'capability_shutdown' });
  await stopping;
  assert.equal(server.listening, false);
  assert.equal(manager.servers.size, 0);
});
