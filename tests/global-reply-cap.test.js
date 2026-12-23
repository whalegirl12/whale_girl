'use strict';

/**
 * 全局回复频率：所有会话合计每分钟最多 30 条。
 * 单会话上限（group.maxRepliesPerMinute）防的是「一个群爆刷」，
 * 这条测的是「每个会话都没超、但加起来停不下来」的情况。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');

const GLOBAL_CAP = 30;

function makeBot() {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  // 单会话闸门开到最大，确保被拦的只能是全局闸门
  config.group.maxRepliesPerMinute = 30;
  config.group.requireAt = false;
  config.group.freeChatChance = 1;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-global-cap-'));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const bot = new Bot({
    config,
    store,
    llm: { isMock: true, model: 'mock', reload() {}, describe() { return {}; } },
    logger: null,
    mockChunkDelayMs: 0,
  });
  return {
    bot,
    config,
    cleanup() {
      store.close();
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
    },
  };
}

let seq = 0;
const groupMsg = (text, chatId) => ({
  platform: 'wechat',
  chatId,
  chatType: 'group',
  senderId: 'wxid_someone',
  senderName: '路人甲',
  text,
  atMe: false,
  msgId: 'g-' + (seq += 1),
});

test('群内插话只查当前群的分钟限额，读不存在的会话不落盘', async (t) => {
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  config.group.maxRepliesPerMinute = 1;
  const group = groupMsg('大家早上好', 'first');
  const key = bot.sessionKey(group);
  const reads = [];
  const readMessages = bot.store.messages.bind(bot.store);
  bot.store.messages = (id, limit) => {
    if (limit === 200) reads.push(id);
    return readMessages(id, limit);
  };
  bot.store.appendMessage(key, { role: 'assistant', text: '早', ts: Date.now() - 500 });
  assert.equal((await bot.decide(group)).reason, 'minute_cap');
  assert.ok(reads.includes(key));
  assert.ok(!reads.includes(undefined));
  assert.equal(bot.store.chatStore.chats.has(''), false);
  const size = bot.store.chatStore.chats.size;
  assert.deepEqual(bot.store.messages(undefined), []);
  assert.deepEqual(bot.store.messages('wechat:g:unseen'), []);
  assert.equal(bot.store.chatStore.chats.size, size);
  assert.notEqual((await bot.decide(groupMsg('大家晚上好', 'other'))).reason, 'minute_cap');
});

test('群引用保留上下文，只按本次回复判断点名和提及', async (t) => {
  const { normalizeInbound } = require('../src/adapters/gateway');
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  config.persona.name = '鲸鲸';
  config.group.freeChatChance = 0;
  const envelope = (reply) => normalizeInbound({
    chat_type: 'group', chat_id: 'fixture', sender_id: 'peer', self_names: ['鲸鲸'],
    text: '（引用甲「@鲸鲸 @小林 开麦」）' + reply, quote_reply_text: reply,
  }, 'wechat');
  const passive = bot.prepareIncoming(envelope('哈哈哈'));
  assert.equal(passive.atMe, false);
  assert.deepEqual(passive.mentionedNames, []);
  assert.match(passive.clean.text, /引用甲/);
  assert.equal((await bot.decide(envelope('哈哈哈'))).action, 'ignore');
  const other = bot.prepareIncoming(envelope('@小红 你看'));
  assert.equal(other.atMe, false);
  assert.deepEqual(other.mentionedNames, ['小红']);
  assert.equal(bot.prepareIncoming(envelope('@鲸鲸 你看')).atMe, true);
  assert.equal(bot.prepareIncoming({ ...envelope('哈哈哈'), replyToBot: true }).msg.addressedToBot, true);
});

test('全局每分钟 30 条：第 31 条被 global_minute_cap 拦住', async () => {
  const { bot, cleanup } = makeBot();
  try {
    let replied = 0;
    // 每条换一个会话，确保单会话闸门不会先命中
    for (let i = 0; i < GLOBAL_CAP; i += 1) {
      const r = await bot.decide(groupMsg('第 ' + i + ' 句话', 'grp_' + i));
      assert.equal(r.action, 'reply', '第 ' + (i + 1) + ' 条应该回：' + JSON.stringify(r).slice(0, 160));
      bot.finalize(r, '好');
      replied += 1;
    }
    assert.equal(replied, GLOBAL_CAP);

    const blocked = await bot.decide(groupMsg('再来一句', 'grp_extra'));
    assert.equal(blocked.action, 'ignore', '全局到 30 后第 31 条应被拦');
    assert.equal(blocked.reason, 'global_minute_cap');
  } finally {
    cleanup();
  }
});
