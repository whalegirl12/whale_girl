'use strict';

/**
 * Bot 每轮回复的 LLM 用量必须只算这一轮自己的请求身份（requestContext）。
 * 否则两个会话并发时后结算的一方会把前一个会话的 token 算进自己的
 * lastUsage，acc.calls > 1 还会让校准跳过样本。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { createCalibration } = require('../src/memory/calibration');
const { DeepSeekClient } = require('../src/llm/client');
const { DEFAULT_CONFIG } = require('../src/infra/config');

function within(promise, ms = 5000, label = 'wait') {
  let timer;
  return Promise.race([
    promise,
    new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('bounded wait timeout: ' + label)), ms); }),
  ]).finally(() => clearTimeout(timer));
}

function tempDir(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-bot-usage-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }));
  return dir;
}

function makeBot(t, llm, { dir = null } = {}) {
  const root = dir || tempDir(t);
  const config = structuredClone(DEFAULT_CONFIG);
  config.links.enabled = false;
  config.features.envContext = false;
  config.websearch.enabled = false;
  config.agentTools = { enabled: true, webSearch: false, plugins: [] };
  config.paths = { ...(config.paths || {}), dataDir: root };
  const store = new Store({ file: path.join(root, 'store.json'), limits: config.memory });
  t.after(() => store.close());
  const calibration = createCalibration({ file: path.join(root, 'calibration.json'), debounceMs: 0 });
  const bot = new Bot({ config, store, llm, mockChunkDelayMs: 0, calibration });
  return { bot, store, config, calibration };
}

function webMessage(chatId, senderId, senderName, text) {
  return { platform: 'web', chatId, chatType: 'private', senderId, senderName, text };
}

async function fakeServer(t, handler) {
  const server = http.createServer(handler);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => {
    server.closeAllConnections?.();
    server.close(resolve);
  }));
  return `http://127.0.0.1:${server.address().port}/v1`;
}

function readBody(req) {
  return new Promise(resolve => {
    const chunks = [];
    req.on('data', chunk => chunks.push(chunk));
    req.on('end', () => resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))));
  });
}

function jsonReply(content, promptTokens) {
  return {
    choices: [{ message: { content }, finish_reason: 'stop' }],
    usage: { prompt_tokens: promptTokens, completion_tokens: 2, total_tokens: promptTokens + 2 },
  };
}

function clientAt(root, baseUrl) {
  return new DeepSeekClient({ logger: null, config: {
    provider: 'deepseek',
    deepseek: {
      apiKey: 'test-only-key-123456', baseUrl, model: 'deepseek-flash', temperature: 0.7,
      maxTokens: 100, timeoutMs: 3000, thinking: false,
    },
    env: {}, paths: { root, dataDir: root, settingsFile: path.join(root, 'settings.json') },
  } });
}

test('Bot 并发两会话：Agent 闭环每轮带独立 requestContext，用量与校准互不串账', async t => {
  const pending = [];
  const url = await fakeServer(t, async (req, res) => {
    const body = await readBody(req);
    const raw = JSON.stringify(body.messages || []);
    const label = raw.includes('会话甲') ? 'A' : raw.includes('会话乙') ? 'B' : '?';
    assert.notEqual(label, '?', '请求应带着本轮用户消息');
    pending.push({ label, res });
    if (pending.length !== 2) return;
    const reply = (target, content, promptTokens, delay) => new Promise(resolve => {
      setTimeout(() => {
        if (!target.res.writableEnded) {
          target.res.writeHead(200, { 'content-type': 'application/json' });
          target.res.end(JSON.stringify(jsonReply(content, promptTokens)));
        }
        resolve();
      }, delay);
    });
    // 先回乙再回甲：甲还在等模型时，乙的用量事件已经写进同一个客户端的事件表。
    await reply(pending.find(item => item.label === 'B'), '回复乙', 222, 0);
    await reply(pending.find(item => item.label === 'A'), '回复甲', 111, 20);
  });
  const dir = tempDir(t);
  const llm = clientAt(dir, url);
  const { bot, calibration } = makeBot(t, llm, { dir });
  const recorded = [];
  const originalRecord = bot.recordUsage.bind(bot);
  bot.recordUsage = (decision, acc) => { recorded.push({ key: decision.key, acc }); return originalRecord(decision, acc); };
  let observed = 0;
  const originalObserve = calibration.observe.bind(calibration);
  calibration.observe = sample => { observed += 1; return originalObserve(sample); };

  const msgA = webMessage('usage-a', 'u-a', '甲', '会话甲：在吗');
  const msgB = webMessage('usage-b', 'u-b', '乙', '会话乙：在吗');
  const [outA, outB] = await Promise.all([
    within(bot.handle(msgA), 5000, 'turn A'),
    within(bot.handle(msgB), 5000, 'turn B'),
  ]);
  assert.equal(outA.action, 'reply');
  assert.equal(outB.action, 'reply');
  assert.match(outA.reply, /回复甲/);
  assert.match(outB.reply, /回复乙/);

  const accByKey = new Map(recorded.map(item => [item.key, item.acc]));
  assert.equal(accByKey.size, 2);
  const accA = accByKey.get(bot.sessionKey(msgA));
  const accB = accByKey.get(bot.sessionKey(msgB));
  assert.equal(accA.calls, 1, '甲只能看到自己的那一次模型调用');
  assert.equal(accB.calls, 1, '乙只能看到自己的那一次模型调用');
  assert.equal(accA.promptTokens, 111);
  assert.equal(accB.promptTokens, 222);
  assert.equal(observed, 2, '两会话都只含单次调用，校准应各收到一个样本');

  const events = llm.usageEvents;
  assert.equal(events.length, 2);
  assert.ok(events.every(event => typeof event.requestId === 'string' && event.requestId.length > 0));
  assert.equal(new Set(events.map(event => event.requestId)).size, 2, '两轮不能共用同一个用量身份');
});

test('Bot Agent 多步工具调用复用同一 requestContext，结算排除并发与无身份事件', async t => {
  const seenContexts = [];
  let contextCount = 0;
  const llm = {
    isMock: false, provider: 'deepseek', model: 'deepseek-flash',
    usageSeq: 0, usageEvents: [],
    supportsAgentTools: () => true,
    supportsWebSearch: () => false,
    createRequestContext: () => ({ id: 'turn-ctx-' + (++contextCount) }),
    async completeAgent({ requestContext }) {
      seenContexts.push(requestContext);
      llm.usageSeq += 1;
      llm.usageEvents.push({
        seq: llm.usageSeq, purpose: 'chat', promptTokens: seenContexts.length === 1 ? 100 : 30,
        completionTokens: 2, at: Date.now(), requestId: requestContext?.id,
      });
      // 同一时刻另一个会话的调用，以及一条没有请求身份的旧客户端/后台事件。
      llm.usageSeq += 1;
      llm.usageEvents.push({ seq: llm.usageSeq, purpose: 'chat', promptTokens: 9999, completionTokens: 7, at: Date.now(), requestId: 'other-session' });
      llm.usageSeq += 1;
      llm.usageEvents.push({ seq: llm.usageSeq, purpose: 'chat', promptTokens: 8888, completionTokens: 7, at: Date.now() });
      if (seenContexts.length === 1) {
        return { finishReason: 'tool_calls', message: { role: 'assistant', content: '', tool_calls: [
          { id: 'call-1', type: 'function', function: { name: 'slang_lookup', arguments: '{"term":"yyds"}' } },
        ] } };
      }
      return { finishReason: 'stop', message: { role: 'assistant', content: '查到了，yyds 是永远的神。' } };
    },
  };
  const { bot } = makeBot(t, llm);
  const out = await bot.handle(webMessage('agent-steps', 'u1', '小海', 'yyds 是什么意思'));
  assert.equal(out.action, 'reply');
  assert.match(out.reply, /永远的神/);
  assert.equal(seenContexts.length, 2, '工具调用后再请求一次最终回答');
  assert.ok(seenContexts[0] && seenContexts[0].id);
  assert.equal(seenContexts[0], seenContexts[1], 'Agent 多步必须共用同一个 requestContext');
  assert.equal(contextCount, 1, '同一轮只创建一个 requestContext');
  assert.ok(bot.lastUsage, '本轮应结算用量');
  assert.equal(bot.lastUsage.promptTokens, 130);
  assert.equal(bot.lastUsage.completionTokens, 4);
});

test('Bot 复读重写重试沿用同一 requestContext，两次调用都计入本轮用量', async t => {
  const seen = [];
  const llm = {
    isMock: false, provider: 'deepseek', model: 'deepseek-flash',
    usageSeq: 0, usageEvents: [],
    supportsAgentTools: () => false,
    supportsTextAgent: () => false,
    supportsWebSearch: () => false,
    createRequestContext: () => ({ id: 'retry-turn-ctx' }),
    async complete(options) {
      seen.push(options.requestContext);
      const first = seen.length === 1;
      llm.usageSeq += 1;
      llm.usageEvents.push({
        seq: llm.usageSeq, purpose: 'chat', promptTokens: first ? 1200 : 800,
        completionTokens: 10, at: Date.now(), requestId: options.requestContext?.id,
      });
      return first ? '早呀' : '今天风好大，吹得我头发都乱了';
    },
  };
  const { bot, store, config } = makeBot(t, llm);
  // 关掉 Agent 闭环，直接走普通 complete 重试路径。
  config.agentTools.enabled = false;
  const msg = webMessage('retry-usage', 'u1', '小海', '在吗');
  const key = bot.sessionKey(msg);
  store.ensureSession(key, { platform: 'web', chatId: msg.chatId, chatType: 'private', title: '' });
  store.appendMessage(key, { role: 'assistant', name: '鲸鲸', text: '早呀', ts: Date.now() });
  const out = await bot.handle(msg);
  assert.equal(out.action, 'reply');
  assert.equal(seen.length, 2, '复读触发一次重写');
  assert.ok(seen[0] && seen[0].id === 'retry-turn-ctx');
  assert.equal(seen[0], seen[1], '重试必须复用同一 requestContext');
  assert.equal(bot.lastUsage.promptTokens, 2000);
  assert.equal(bot.lastUsage.completionTokens, 20);
});

test('Bot 流式回复把本轮 requestContext 传给 llm.stream 并按它结算用量', async t => {
  const seen = [];
  const llm = {
    isMock: false, provider: 'deepseek', model: 'deepseek-flash',
    usageSeq: 0, usageEvents: [],
    supportsAgentTools: () => false,
    supportsTextAgent: () => false,
    supportsWebSearch: () => false,
    createRequestContext: () => ({ id: 'stream-turn-ctx' }),
    async *stream(options) {
      seen.push(options);
      llm.usageSeq += 1;
      llm.usageEvents.push({
        seq: llm.usageSeq, purpose: 'chat', promptTokens: 321, completionTokens: 5,
        at: Date.now(), requestId: options.requestContext?.id,
      });
      llm.usageSeq += 1;
      llm.usageEvents.push({
        seq: llm.usageSeq, purpose: 'chat', promptTokens: 777, completionTokens: 5,
        at: Date.now(), requestId: 'concurrent-turn',
      });
      yield '流式';
      yield '回复';
    },
  };
  const { bot, config } = makeBot(t, llm);
  config.agentTools.enabled = false;
  const decision = await bot.decide(webMessage('stream-usage', 'u1', '小海', '说一句'));
  assert.equal(decision.action, 'reply');
  let acc = null;
  const originalRecord = bot.recordUsage.bind(bot);
  bot.recordUsage = (d, value) => { acc = value; return originalRecord(d, value); };
  const pieces = [];
  for await (const piece of bot.generate(decision)) pieces.push(piece);
  assert.equal(pieces.join(''), '流式回复');
  assert.equal(seen.length, 1);
  assert.ok(seen[0].requestContext && seen[0].requestContext.id === 'stream-turn-ctx');
  assert.equal(acc.calls, 1, '并发的另一轮流式用量不能被算进来');
  assert.equal(acc.promptTokens, 321);
  assert.equal(bot.lastUsage.promptTokens, 321);
  assert.equal(bot.lastUsage.completionTokens, 5);
});
