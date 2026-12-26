'use strict';

// 远程控制台人设表单新增：情绪表达（emoji/颜文字概率）、主动性与主人名单。
// 用假内核记录控制台发来的写请求，确认字段映射、持久化接口和校验都由控制台负责。
const assert = require('node:assert/strict');
const { once } = require('node:events');
const http = require('node:http');
const { randomBytes } = require('node:crypto');
const { test } = require('node:test');
const { createConsole } = require('../tools/remote-console/server');

async function listen(server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return 'http://127.0.0.1:' + server.address().port;
}

test('人设表单可回显并保存情绪用量、主动性和主人名单', async t => {
  const token = randomBytes(24).toString('hex');
  const persona = {
    name: '鲸鲸', age: '20', job: '', appearance: '', personality: '', background: '', customPrompt: '',
    ownerName: '主人', emoji: '正常', proactive: true, opinions: true, masterRoast: true,
    master: { names: ['alice'], wxids: [] },
  };
  const config = { persona: { emojiLevel: '', master: { names: ['alice'], wxids: [] } }, chat: { emojiChance: 0 } };
  const posts = [];
  const upstream = http.createServer(async (req, res) => {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    const body = raw ? JSON.parse(raw) : null;
    let payload;
    if (req.url === '/api/persona' && req.method === 'GET') payload = { persona };
    if (req.url === '/api/persona' && req.method === 'POST') {
      posts.push(['/api/persona', body]);
      payload = { ok: true };
    }
    if (req.url === '/api/config' && req.method === 'GET') payload = { config };
    if (req.url === '/api/config' && req.method === 'POST') {
      posts.push(['/api/config', body]);
      payload = { ok: true };
    }
    res.writeHead(payload ? 200 : 404, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(payload ? { ok: true, ...payload } : { ok: false }));
  });
  await listen(upstream);
  t.after(() => upstream.listening && new Promise(resolve => { upstream.close(resolve); upstream.closeAllConnections(); }));
  const consoleServer = createConsole({ token, whalePort: upstream.address().port });
  const base = await listen(consoleServer);
  t.after(() => new Promise(resolve => { consoleServer.close(resolve); consoleServer.closeAllConnections(); }));
  const get = path => fetch(base + path, { headers: { Authorization: 'Bearer ' + token } });
  const post = body => fetch(base + '/console/identity', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });

  await t.test('回显内核实际生效的情绪概率与主人名单', async () => {
    const state = await (await get('/console/identity')).json();
    assert.equal(state.emojiPercent, 30, 'emojiLevel 为空时内核按“正常”=30% 生效');
    assert.equal(state.proactive, true);
    assert.equal(state.opinions, true);
    assert.equal(state.masterRoast, true);
    assert.equal(state.masterNames, 'alice');
    assert.equal(state.masterWxids, '');
  });

  await t.test('情绪用量通过 /api/persona 保存，0% 必须同时设 emoji=关', async () => {
    posts.length = 0;
    assert.equal((await post({ emojiPercent: 65, proactive: false, opinions: false, masterRoast: false })).status, 200);
    assert.deepEqual(posts, [['/api/persona', {
      emojiChance: 0.65, emoji: '正常', proactive: false, opinions: false, masterRoast: false,
    }]]);
    posts.length = 0;
    assert.equal((await post({ emojiPercent: 0 })).status, 200);
    assert.deepEqual(posts, [['/api/persona', { emojiChance: 0, emoji: '关' }]]);
    for (const bad of [-1, 101, 33.3, '30', null]) {
      posts.length = 0;
      assert.equal((await post({ emojiPercent: bad })).status, 400, JSON.stringify(bad));
      assert.equal(posts.length, 0);
    }
  });

  await t.test('主人名单按行去重、去空白，并通过配置补丁写 persona.master', async () => {
    posts.length = 0;
    assert.equal((await post({ masterNames: 'alice\n  示例好友  \n\nalice\n', masterWxids: 'wxid_one\nwxid_two\n' })).status, 200);
    assert.deepEqual(posts, [['/api/config', { patch: {
      'persona.master.names': ['alice', '示例好友'],
      'persona.master.wxids': ['wxid_one', 'wxid_two'],
    } }]]);
    posts.length = 0;
    assert.equal((await post({ masterWxids: '' })).status, 200);
    assert.deepEqual(posts, [['/api/config', { patch: { 'persona.master.wxids': [] } }]]);
    for (const bad of [
      { masterNames: Array.from({ length: 21 }, (_, i) => '人' + i).join('\n') },
      { masterNames: 'x'.repeat(81) },
      { masterWxids: 'w'.repeat(121) },
      { masterNames: 42 },
    ]) {
      posts.length = 0;
      assert.equal((await post(bad)).status, 400, JSON.stringify(bad).slice(0, 60));
      assert.equal(posts.length, 0);
    }
  });
});
