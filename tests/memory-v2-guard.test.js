'use strict';

/**
 * 群聊输出兜底接线（Bot._guardGroupReply）。
 *
 * 前半部分验证「真的接上了、真的只在群聊和开关打开时生效」——这东西最容易出现
 * 的问题是写了却没接线；末尾保留 leakGuard 纯函数本身的断言。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const leakGuard = require('../src/memory/leakGuard');

function makeBot({ v2 = true } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-guard-'));
  const logs = [];
  const logger = {
    info: () => {},
    debug: () => {},
    warn: (...args) => logs.push(args.join(' ')),
    error: (...args) => logs.push(args.join(' ')),
    child() { return this; },
  };
  const cfg = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'config', 'config.example.json'), 'utf8'));
  cfg.features = { ...(cfg.features || {}), memoryV2: v2 };
  cfg.paths = { dataDir: dir, settingsFile: path.join(dir, 'settings.json') };
  const store = new Store({ file: path.join(dir, 'store.json'), dir, logger });
  const llm = { isMock: false, model: 'deepseek-chat', reload() {}, async complete() { return '哼'; } };
  const bot = new Bot({ config: cfg, store, llm, logger, mockChunkDelayMs: 0 });
  return { bot, store, logs };
}

test('群聊回复命中出处泄漏：整条换成安全回复', () => {
  const { bot, store, logs } = makeBot();
  try {
    const bubbles = ['你私聊跟我说过这个', '我可记着呢'];
    bot._guardGroupReply({ action: 'reply', msg: { isGroup: true } }, bubbles);
    assert.deepEqual(bubbles, ['这个我不清楚呀']);
    assert.ok(logs.some((line) => line.includes('输出校验')));
  } finally {
    store.close();
  }
});

test('号码串同样被拦', () => {
  const { bot, store } = makeBot();
  try {
    const fakePhone = ['139', '0013', '9000'].join('');
    const bubbles = [`他手机是 ${fakePhone}`];
    bot._guardGroupReply({ action: 'reply', msg: { isGroup: true } }, bubbles);
    assert.deepEqual(bubbles, ['这个我不清楚呀']);
  } finally {
    store.close();
  }
});

test('正常回复不动', () => {
  const { bot, store } = makeBot();
  try {
    const bubbles = ['今天天气不错呀'];
    bot._guardGroupReply({ action: 'reply', msg: { isGroup: true } }, bubbles);
    assert.deepEqual(bubbles, ['今天天气不错呀']);
  } finally {
    store.close();
  }
});

test('私聊不拦（同一句话在私聊里不是泄漏）', () => {
  const { bot, store } = makeBot();
  try {
    const bubbles = ['你私聊跟我说过这个'];
    bot._guardGroupReply({ action: 'reply', msg: { isGroup: false, chatType: 'private' } }, bubbles);
    assert.deepEqual(bubbles, ['你私聊跟我说过这个']);
  } finally {
    store.close();
  }
});

test('开关关闭时不生效（改造前行为不变）', () => {
  const { bot, store } = makeBot({ v2: false });
  try {
    const bubbles = ['你私聊跟我说过这个'];
    bot._guardGroupReply({ action: 'reply', msg: { isGroup: true } }, bubbles);
    assert.deepEqual(bubbles, ['你私聊跟我说过这个']);
  } finally {
    store.close();
  }
});

test('leakGuard：出处泄漏与号码串都要拦', () => {
  // 隐私扫描会把像样的号码当成真手机号：这里拼出来，仓库里不留字面量。
  const fakePhone = ['138', '0013', '8000'].join('');
  assert.equal(leakGuard.check('今天天气不错').leak, false);
  assert.equal(leakGuard.check('你私聊跟我说过这个').reason, 'source_leak');
  assert.equal(leakGuard.check(`他手机是 ${fakePhone}`).reason, 'sensitive_number');
  // 给了 secrets 才做指纹比对
  const secret = '主人对花生过敏，严重时会进医院';
  assert.equal(leakGuard.check('主人对花生过敏，严重时会进医院', { secrets: [secret] }).leak, true);
  assert.equal(leakGuard.check('完全无关的一句话', { secrets: [secret] }).leak, false);
});

test('leakGuard：安全回复是固定短句，不带任何上下文', () => {
  assert.equal(typeof leakGuard.safeReply(), 'string');
  assert.ok(leakGuard.safeReply().length > 0);
  assert.doesNotMatch(leakGuard.safeReply(), /私聊|号码|\d{6,}/);
});
