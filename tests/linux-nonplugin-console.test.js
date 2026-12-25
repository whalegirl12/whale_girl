'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { createConsole } = require('../tools/remote-console/server');

async function listen(server) {
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  return server.address().port;
}

function close(server) {
  return new Promise(resolve => server.close(resolve));
}

async function post(port, token, route, body) {
  const response = await fetch(`http://127.0.0.1:${port}${route}`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  return { response, result: await response.json() };
}

function fixtureWhale(calls) {
  return http.createServer((req, res) => {
    calls.push({ method: req.method, url: req.url });
    const send = value => {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(value));
    };
    if (req.method === 'GET' && req.url === '/api/features') {
      return send({ ok: true, features: [{ key: 'stickers', value: true }] });
    }
    if (req.method === 'GET' && req.url === '/api/config') {
      return send({ ok: true, config: { sticker: {
        dir: 'data/stickers', demandChance: 0.7, ensureSend: false, collectReceived: false,
      } } });
    }
    if (req.method === 'GET' && req.url === '/api/stickers/status') {
      return send({ ok: true, pending: 0, emotions: [{
        key: 'default', label: '默认', count: 1,
        items: [{ id: 'one.png', name: 'one.png' }],
      }] });
    }
    if (req.method === 'GET' && req.url === '/api/moments/settings') {
      return send({ ok: true, autoLike: false, autoReadEveryHours: 0, autoLikeMaxPerDay: 0 });
    }
    if (req.method === 'GET' && req.url === '/api/moments/publish-settings') {
      return send({ ok: true, featureEnabled: false, enabled: false, withImage: false, interval: 1, maxPerDay: 1 });
    }
    if (req.method === 'GET' && req.url === '/api/moments/latest') {
      return send({ ok: true, snapshot: { items: [] } });
    }
    if (req.method === 'GET' && req.url === '/api/status') {
      return send({ ok: true, gateways: [{ platform: 'wechat', bridge: { account: 'fixture-account', online: true, accountOk: true, uia: true } }] });
    }
    if (req.method === 'POST' && req.url === '/api/moments/read') {
      return send({ ok: true, id: '00000000-0000-4000-8000-000000000001' });
    }
    if (req.method === 'POST') return send({ ok: true });
    res.writeHead(404, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: false }));
  });
}

test('Linux sticker and Moments management expose only verified actions and reject unsafe paths', async t => {
  const calls = [];
  const whale = fixtureWhale(calls);
  const whalePort = await listen(whale);
  t.after(() => close(whale));
  const controls = [];
  const token = 'b'.repeat(48);
  const server = createConsole({
    token, whalePort, linuxRuntime: true,
    controlLauncher: async action => {
      controls.push(action);
      throw new Error('Linux must not call Windows launcher controls');
    },
  });
  const port = await listen(server);
  t.after(() => close(server));

  const stickers = await post(port, token, '/console/page', { page: 'stickers' });
  assert.equal(stickers.response.status, 200);
  assert.equal(stickers.result.sticker.collectAvailable, false);
  assert.equal(stickers.result.sticker.folderOpenAvailable, false);
  assert.equal(stickers.result.sticker.folderConfigAvailable, false);
  assert.equal(stickers.result.sticker.manageable, true);
  assert.equal(stickers.result.sticker.categories[0].id, 'default');

  for (const [action, body, message] of [
    ['sticker-collect', { enabled: true }, /不支持自动收集/],
    ['sticker-open', {}, /不能.*文件夹/],
    ['sticker-open-collected', {}, /收集文件夹/],
    ['sticker-folder', { folder: 'data/other' }, /不提供表情包目录设置/],
  ]) {
    const result = await post(port, token, '/console/page-command', { action, body });
    assert.equal(result.response.status, 409, action);
    assert.match(result.result.error, message);
  }
  assert.ok(!calls.some(call => call.method === 'POST' && /stickers|config/.test(call.url)));
  assert.deepEqual(controls, []);

  const category = await post(port, token, '/console/page-command',
    { action: 'sticker-category', body: { action: 'add', label: '测试分类' } });
  assert.equal(category.response.status, 200);
  const sending = await post(port, token, '/console/page-command',
    { action: 'sticker-send', body: { emotion: 'default', confirm: true } });
  assert.equal(sending.response.status, 200);
  assert.ok(calls.some(call => call.url === '/api/stickers/category'));
  assert.ok(calls.some(call => call.url === '/api/stickers/test'));

  const beforeMoments = calls.length;
  const moments = await post(port, token, '/console/page', { page: 'moments' });
  assert.equal(moments.response.status, 200);
  assert.equal(moments.result.moments.available, false);
  assert.equal(moments.result.moments.readAvailable, false);
  assert.match(moments.result.moments.reason, /真实客户端验证/);
  assert.equal(calls.length, beforeMoments);

  for (const [action, body] of [
    ['read-moments', {}],
    ['moments-action', { operation: 'like', publisher: 'fixture', keyword: 'fixture', confirm: true }],
    ['moments-publish-now', { confirm: true, withImage: false }],
    ['moments-auto', { autoLike: true, hours: 0, limit: 1 }],
    ['moments-publish-toggle', { enabled: true }],
    ['moments-publish-save', {
      featureEnabled: true, enabled: false, withImage: false, interval: 1, maxPerDay: 1, confirm: false,
    }],
  ]) {
    const result = await post(port, token, '/console/page-command', { action, body });
    assert.equal(result.response.status, 409, action);
    assert.match(result.result.error, /Linux/);
  }
  assert.deepEqual(controls, []);

  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  assert.match(app, /function markUnavailable/);
  assert.match(app, /markUnavailable\(collect,/);
  assert.match(app, /markUnavailable\(openCollected,/);
  assert.match(app, /Linux 原生录音发送验证不会伪造/);
});

test('Windows sticker, Moments and voice paths retain their existing launcher behavior', async t => {
  const calls = [];
  const whale = fixtureWhale(calls);
  const whalePort = await listen(whale);
  t.after(() => close(whale));
  const controls = [];
  const token = 'c'.repeat(48);
  const server = createConsole({
    token, whalePort, linuxRuntime: false,
    controlLauncher: async (action, payload) => {
      controls.push({ action, payload });
      if (action === 'voice-read') return {
        ok: true,
        available: true, enabled: false, probability: 0, hotkey: 'Ctrl+Alt', timeout: 85,
        groups: true, privateChats: true, profiles: [], provider: 'breezeblue', model: '', voice: '',
        instructions: '', devices: [], device: '', test: null,
      };
      return { ok: true, data: { ok: true } };
    },
  });
  const port = await listen(server);
  t.after(() => close(server));

  const stickers = await post(port, token, '/console/page', { page: 'stickers' });
  assert.equal(stickers.result.sticker.collectAvailable, true);
  assert.equal(stickers.result.sticker.folderOpenAvailable, true);
  assert.equal((await post(port, token, '/console/page-command',
    { action: 'sticker-collect', body: { enabled: true } })).response.status, 200);
  const open = await post(port, token, '/console/page-command', { action: 'sticker-open', body: {} });
  assert.equal(open.response.status, 200);
  assert.equal(controls[0].action, 'sticker-open');

  const moments = await post(port, token, '/console/page', { page: 'moments' });
  assert.equal(moments.result.moments.available, true);
  assert.equal(moments.result.moments.readAvailable, true);
  const read = await post(port, token, '/console/page-command', { action: 'read-moments', body: {} });
  assert.equal(read.response.status, 200);
  assert.equal(read.result.id, '00000000-0000-4000-8000-000000000001');
  const publish = await post(port, token, '/console/page-command',
    { action: 'moments-publish-now', body: { confirm: true, withImage: false } });
  assert.equal(publish.response.status, 200);
  assert.ok(calls.some(call => call.url === '/api/moments/read'));
  assert.ok(calls.some(call => call.url === '/api/moments/publish-test'));

  const voice = await post(port, token, '/console/page', { page: 'voice' });
  assert.equal(voice.result.voice.available, true);
  assert.equal(controls.at(-1).action, 'voice-read');
});

test('Linux text publisher, diary and reminder commands reach the paired kernel', async t => {
  const calls = [];
  const whale = fixtureWhale(calls);
  const whalePort = await listen(whale);
  t.after(() => close(whale));
  const token = 'a'.repeat(48);
  const server = createConsole({ token, whalePort, linuxRuntime: true, linuxText: true });
  const port = await listen(server);
  t.after(() => close(server));
  const { result } = await post(port, token, '/console/page', { page: 'moments' });
  assert.equal(result.moments.online, true);
  assert.equal(result.moments.nativeFeed, true);
  assert.equal(result.moments.readAvailable, true);
  for (const [action, body, path] of [
    ['moments-publish-toggle', { enabled: true }, '/api/moments/publish-settings'],
    ['moments-publish-now', { confirm: true, withImage: false }, '/api/moments/publish-test'],
    ['generate-diary', {}, '/api/diary/generate'],
    ['cancel-reminder', {}, '/api/reminders/cancel'],
  ]) {
    const reply = await post(port, token, '/console/page-command', { action, body, value: 'fixture' });
    assert.equal(reply.response.status, 200, action);
    assert.equal(calls.at(-1).url, path);
  }
  const image = await post(port, token, '/console/page-command',
    { action: 'moments-publish-now', body: { confirm: true, withImage: true } });
  assert.equal(image.response.status, 200);
});

test('publish-only polling leaves other Moments tasks untouched and requires matching account', () => {
  const { create } = require('../src/services/features/moments');
  const calls = [];
  const api = create({
    gateways: new Map([['wechat', { bridgeStatus: () => ({ online: true }),
      bridge: { accountOk: true, account: 'one' } }]]),
    moments: { claim: () => { throw new Error('unexpected read claim'); } },
    momentsPublisher: { claim: account => { calls.push(account); return { action: 'publish' }; } },
  });
  const claim = account => api['moments.claim@1']({ account, publishOnly: true }).job;
  assert.equal(claim('two'), null);
  assert.equal(claim('one').action, 'publish');
  assert.deepEqual(calls, ['one']);
});
