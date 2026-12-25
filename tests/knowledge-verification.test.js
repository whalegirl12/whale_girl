'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { eligible, catalog } = require('../src/pipeline/chatAgentTools');
const { createHash, randomUUID } = require('node:crypto');
const sample = require('./fixtures/plugin-agent-tool/plugin.json');
const { buildPlugin } = require('./fixtures/plugin-agent-tool/build');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-agent-chat-'));
  const config = structuredClone(DEFAULT_CONFIG);
  config.paths = { root, dataDir: root, configFile: path.join(root, 'config.json') };
  config.agentTools = { enabled: true, webSearch: true, plugins: [] };
  const store = new Store({ file: path.join(root, 'store.json'), limits: config.memory });
  const llm = { isMock: false, supportsAgentTools: () => true, reload() {}, describe() { return {}; } };
  const bot = new Bot({ config, store, llm, logger: null, mockChunkDelayMs: 0 });
  t.after(() => { store.close(); fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }); });
  return bot;
}
const call = (id, name, args) => ({ finishReason: 'tool_calls', message: { role: 'assistant', content: '不应提前显示',
  tool_calls: [{ id, type: 'function', function: { name, arguments: JSON.stringify(args) } }] } });
const stop = content => ({ finishReason: 'stop', message: { role: 'assistant', content } });
const msg = { platform: 'web', chatId: 's1', chatType: 'private', senderId: 'u1', senderName: '测试', text: '这个说法是什么意思？' };


test('真实 Bot 教学写盘、提示词召回与 Agent 查询', async t => {
 const bot = fixture(t);
 const taught = await bot.handle({ ...msg, text: '记住：售后服务在星期三开放' });
 assert.match(taught.reply, /已记入/);
 const entries = require('../src/memory/knowledge').store(bot.config).load();
 assert.equal(entries.length, 1);
 let invoked = false;
 bot.searchForChat = async () => null;
 bot.llm.completeAgent = async (input) => {
   invoked = true;
   assert(JSON.stringify(input).includes('售后服务在星期三开放')); return stop('星期三开放');
 };
 const reply = await bot.handle({ ...msg, text: '售后服务什么时候开放？' });
 assert(invoked); assert.match(reply.reply, /星期三/);
 const tool = catalog(bot, undefined, msg).find(e => e.name === 'knowledge_search');
 const result = await tool.execute({ query: '售后服务' }, {});
 assert.equal(result.items[0].text, '售后服务在星期三开放');
});
test('管理界面编辑文档知识后保留来源', t => {
 const bot = fixture(t); const kb = require('../src/memory/knowledge').store(bot.config);
 kb.importDocument({ admin: true }, { name: '售后.md', text: '售后文档内容' });
 const old = kb.load()[0];
 kb.put({ admin: true }, { id: old.id, scope: old.scope, key: old.key, text: '修改后的售后文档内容' });
 assert.equal(kb.load()[0].source, '售后.md');
});

