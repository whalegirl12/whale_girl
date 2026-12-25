'use strict';

/**
 * 昵称命中主人名单但 senderId 对不上时的告警，必须指向真实可用的本机接口，
 * 不能把用户导去一个不存在的「诊断页最近发言者」，也不能把原始 id 写进日志。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');

test('主人名单昵称命中但 senderId 不符时，告警指向 /api/debug/state 且不泄露原始 id', async (t) => {
  const config = structuredClone(DEFAULT_CONFIG);
  config.persona.master = { names: ['Master'], wxids: ['wxid_test_boss'] };
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-master-warning-'));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  t.after(() => {
    store.close();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  });

  const warnings = [];
  const logger = {
    info() {},
    debug() {},
    warn(message) { warnings.push(String(message)); },
    error() {},
  };
  const bot = new Bot({
    config, store, logger, mockChunkDelayMs: 0,
    llm: { isMock: true, model: 'mock', reload() {}, describe() { return {}; } },
  });

  await bot.decide({
    platform: 'wechat', chatId: 'wxid_test_sender', chatType: 'private',
    senderId: 'wxid_test_sender', senderName: 'Master', text: '在吗',
  });

  const warning = warnings.find(line => line.includes('命中主人名单'));
  assert.ok(warning, '昵称命中、id 不符时应输出一次告警');
  assert.match(warning, /GET \/api\/debug\/state/);
  assert.match(warning, /senders\[\]\.uid/);
  assert.doesNotMatch(warning, /诊断页最近发言者/);
  assert.doesNotMatch(warning, /wxid_test_sender/, '日志只写短哈希，不写原始 senderId');
  assert.doesNotMatch(JSON.stringify(warnings), /wxid_test_sender/);
});

test('告警里写的 /api/debug/state 确实已注册', () => {
  const routes = {};
  require('../src/http/routes/debug')({
    get(pathname) { routes[pathname] = 'GET'; },
    post(pathname) { routes[pathname] = 'POST'; },
  });
  assert.equal(routes['/api/debug/state'], 'GET');
});
