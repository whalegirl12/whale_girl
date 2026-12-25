'use strict';

/**
 * 别人叫她但不 @ 的情况：句尾叫名字、被人骂但没 @，都得理。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const persona = require('../src/persona');

function makeBot({ llm } = {}) {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-call-'));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const bot = new Bot({
    config, store, logger: null, mockChunkDelayMs: 0,
    llm: llm || { isMock: true, model: 'mock', reload() {}, describe() { return {}; } },
  });
  return { bot, config, store, cleanup() { store.close(); fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }); } };
}

const g = (text, extra = {}) => ({
  platform: 'wechat', chatId: 'g-call', chatType: 'group',
  senderId: 'wxid_stranger', senderName: '路人', text, chatTitle: '深海鱼塘', ...extra,
});

test('句尾叫名字也算在叫她：你好响呀鲸鲸', () => {
  const { cleanup } = makeBot();
  const r = persona.cleanIncomingForPersona('你好响呀鲸鲸', DEFAULT_CONFIG);
  assert.equal(r.hadAlias, true);
  assert.equal(r.text, '你好响呀');
  cleanup();
});

test('句中说名字也算：鲸鲸你别装了', () => {
  const r = persona.cleanIncomingForPersona('鲸鲸你别装了', DEFAULT_CONFIG);
  assert.equal(r.hadAlias, true);
});

test('「小鲸鱼」不能误判成「小鲸」叫她', () => {
  const r = persona.cleanIncomingForPersona('@小鲸鱼 你好', DEFAULT_CONFIG);
  assert.equal(r.hadAlias, false);
});

test('「大肥鱼人工智能」这种连写也要认出来', () => {
  // 名字后面直接跟汉字，也要算叫到她
  const cfg = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  cfg.persona.aliases = ['鲸鲸', '大肥鱼'];
  assert.equal(persona.cleanIncomingForPersona('大肥鱼人工智能是吧', cfg).hadAlias, true);
  assert.equal(persona.cleanIncomingForPersona('这大肥鱼是不是人工智能', cfg).hadAlias, true);
  // 但更长的昵称不能被截断
  assert.equal(persona.cleanIncomingForPersona('大肥鱼儿来了', cfg).hadAlias, false);
});

test('图片描述里出现名字不算叫她', () => {
  const r = persona.cleanIncomingForPersona('（对方发了一张图片，图里是：有人 @鲸鲸 骂了一句）', DEFAULT_CONFIG);
  assert.equal(r.hadAlias, false);
});

test('群里句尾叫她，会真的接话', async () => {
  const { bot, cleanup } = makeBot();
  const r = await bot.decide(g('你好响呀鲸鲸'));
  assert.equal(r.action, 'reply');
  cleanup();
});

test('被骂但没 @，只要她刚说过话就正常回应', async () => {
  const { bot, cleanup } = makeBot();
  // 先让她在群里说一句，制造「刚说过话」的上下文
  const first = await bot.decide(g('@鲸鲸 在吗', { atMe: true }));
  bot.finalize(first, '在');
  const r = await bot.decide(g('你就是个傻逼'));
  assert.equal(r.action, 'reply');
  assert.ok(r.canned || r.system, '应该有回应');
  cleanup();
});

test('群里随便有人骂人、跟她没关系时不开炮', async () => {
  const { bot, cleanup } = makeBot();
  const r = await bot.decide(g('张三你个傻逼'));
  assert.equal(r.action, 'ignore');
  cleanup();
});

test('被骂且刚说过话，不再强行改写模型的软回复', async () => {
  const llm = { isMock: false, model: 'qwen-plus', reload() {}, async complete() { return '别生气，我理解你'; } };
  const { bot, cleanup } = makeBot({ llm });
  const first = await bot.decide(g('@鲸鲸 在吗', { atMe: true }));
  bot.finalize(first, '在');
  const out = await bot.handle(g('傻逼'));
  assert.equal(out.action, 'reply');
  assert.match(out.reply, /别生气|我理解/, '按模型原意保留，不再换狠话');
  cleanup();
});

const { normalizeInbound } = require('../src/adapters/gateway');
for (const [label, text, extra, expected] of [
  ['点名他人不随机插话', '@小红 你请客吗', {}, 'ignore'],
  ['对别人说开麦', '@小红 开麦', {}, 'ignore'],
  ['引用他人的原文点名不算召唤', '（引用小红「@鲸鲸 开麦」）你请客吗', { reply_to_name: '小红', reply_body: '你请客吗' }, 'ignore'],
  ['引用别人后明确叫鲸鲸', '（引用小红「你好」）鲸鲸你觉得呢', { reply_to_name: '小红', reply_body: '鲸鲸你觉得呢' }, 'reply'],
  ['引用鲸鲸', '（引用鲸鲸「火锅」）你呢', { reply_to_bot: true, reply_body: '你呢' }, 'reply'],
  ['第三人称不随机插话', '他刚才已经说过了', {}, 'ignore'],
  ['公开问大家', '大家觉得他讲得怎么样？', {}, 'reply'],
  ['公开问题', '大家想吃什么？', {}, 'reply'],
]) {
  test(label, async t => {
    const { bot, config, cleanup } = makeBot();
    t.after(cleanup);
    Object.assign(config.group, { freeChat: true, freeChatChance: 1 });
    bot.rng = () => 0;
    const msg = normalizeInbound({ chat_id: 'room', chat_type: 'group', sender_id: 'member', text, ...extra }, 'wechat', { local: true });
    const result = await bot.decide(msg);
    assert.equal(result.action, expected, result.reason);
  });
}

test('同一人接着问鲸鲸可以回复，另一成员插话后不抢答指向不明的你', async t => {
  const { bot, cleanup } = makeBot();
  t.after(cleanup);
  const first = await bot.decide(g('@鲸鲸 晚饭吃什么', { atMe: true }));
  bot.finalize(first, '火锅吧');
  assert.equal((await bot.decide(g('你喜欢什么口味'))).action, 'reply');
  await bot.decide(g('我推荐川菜', { senderId: 'another', senderName: '小红' }));
  assert.equal((await bot.decide(g('那你推荐哪家'))).action, 'ignore');
  assert.equal((await bot.decide(g('鲸鲸你推荐哪家'))).action, 'reply');
});

test('未装插件时内置判断拦截 OTHER，点名和关闭判断均绕过模型', async t => {
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  const first = await bot.decide(g('@鲸鲸 晚饭吃什么', { atMe: true }));
  bot.finalize(first, '火锅吧');
  const calls = [];
  bot.llm.isMock = false;
  bot.llm.complete = async request => {
    if (request.system.startsWith('判断群聊')) {
      calls.push(request);
      return 'OTHER';
    }
    return '我喜欢微辣';
  };
  const second = await bot.decide(g('那你呢'));
  assert.equal(second.reason, 'address_model_other');
  assert.equal(calls.length, 1);
  assert.ok(!calls[0].turns[0].content.includes('wxid_stranger'));
  assert.equal((await bot.decide(g('鲸鲸你呢'))).action, 'reply');
  config.group.addressModel = false;
  assert.equal((await bot.decide(g('你喜欢哪种'))).action, 'reply');
  assert.equal(calls.length, 1);
});

test('模型按群及上下文缓存，失败三次暂停五分钟，取消信号向上传递', async t => {
  const { bot, cleanup } = makeBot();
  t.after(cleanup);
  let calls = 0;
  let answer = 'OTHER';
  const rows = [{role:'assistant', text:'火锅吧', ts:10000}];
  bot.store.messages = () => rows;
  bot.llm.isMock = false;
  bot.llm.complete = async () => { calls++; return answer; };
  const ask = (key, nowMs = 11000, signal) => bot.addressJudge.skip(bot, {
    key, nowMs, signal, msg: { senderId: 'member', cleanText: '你呢' },
  });
  assert.equal(await ask('a'), true);
  assert.equal(await ask('a'), true);
  assert.equal(calls, 1);
  answer = 'BOT';
  assert.equal(await ask('b'), false);
  rows.push({ role: 'user', text: '我吃过了', uid: 'friend' });
  answer = 'UNSURE';
  assert.equal(await ask('a'), false);
  assert.equal(calls, 3);
  answer = 'OTHER 或 BOT';
  for (let i = 0; i < 4; i++) assert.equal(await ask('c'), false);
  assert.equal(calls, 6);
  answer = 'OTHER';
  assert.equal(await ask('c', 312000), true);
  await assert.rejects(ask('d', 11000, AbortSignal.abort()), { name: 'AbortError' });
  assert.equal(await ask('e', 400000), false);
  assert.equal(calls, 7);
});

test('归属模型不响应时限时放行并中止请求', async t => {
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  config.group.addressTimeoutMs = 500;
  bot.store.messages = () => [{ role: 'assistant', text: '火锅吧', ts: 10000 }];
  let request;
  bot.llm.isMock = false;
  bot.llm.complete = input => {
    request = input;
    return new Promise(resolve => {
      const timer = setTimeout(() => resolve('OTHER'), 2000);
      t.after(() => clearTimeout(timer));
    });
  };
  assert.equal(await bot.addressJudge.skip(bot, {
    key: 'room', msg: { senderId: 'member', cleanText: '你呢' }, nowMs: 11000,
  }), false);
  assert.equal(request.signal.aborted, true);
});
