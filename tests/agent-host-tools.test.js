'use strict';

/**
 * 聊天里的个人 Agent 工具（宿主能力版）回归。
 *
 * 锁四件事：
 *   1. 工具清单随会话裁剪（群聊没有朋友圈/日记；非主人没有通讯录）；
 *   2. 参数由宿主注入（chatId/chatType/account），模型只填它该填的；
 *   3. 输出只投影能说的字段（wxid、账号、语音厂商与指令一律不出）；
 *   4. 朋友圈互动的同意语义按原先的「主人点按钮」：主人这一条没明说就不动手。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const { catalog, brief, budgetFor } = require('../src/pipeline/chatAgentTools');
const { runAgentLoop } = require('../src/pipeline/agentLoop');
const { DEFAULT_CONFIG } = require('../src/infra/config');

function makeBot({ hosts = {}, modules = {} } = {}) {
  const calls = [];
  const config = structuredClone(DEFAULT_CONFIG);
  config.agentTools = { enabled: true, webSearch: true, plugins: [] };
  const bot = {
    config,
    llm: { isMock: false, supportsAgentTools: () => true, supportsTextAgent: () => true,
      supportsWebSearch: () => false, reload() {}, describe() { return {}; } },
    capabilities: {
      hasProviders: () => false,
      async invokeHost(name, input) {
        calls.push([name, input]);
        if (!hosts[name]) throw Object.assign(new Error('capability_not_implemented'), { code: 'capability_not_implemented' });
        return hosts[name](input);
      },
    },
    store: { searchArchive: () => [] },
    ...modules,
  };
  return { bot, calls };
}

const MASTER = { isMaster: true, text: '' };
const msg = (patch = {}) => ({ platform: 'wechat', chatType: 'private', chatId: 'wx-1',
  senderId: 'u1', senderName: '主人', ...MASTER, ...patch });
const toolOf = (bot, name, message = msg()) => catalog(bot, undefined, message).find(tool => tool.name === name);

test('清单随会话裁剪：群聊没有朋友圈和日记，非主人没有通讯录', () => {
  const { bot } = makeBot({ modules: { contacts: {}, diary: {}, moments: {} } });
  const names = message => catalog(bot, undefined, message).map(tool => tool.name);

  assert.deepEqual(names(msg()), ['slang_lookup', 'knowledge_search', 'web_search', 'context_lookup',
    'memory_recall', 'contact_lookup', 'self_status', 'diary_read', 'moments_read', 'voice_status', 'moments_interact']);
  // 群聊：朋友圈、日记只在私聊出现（沿用原来的门槛），通讯录仍可用（主人）
  assert.deepEqual(names(msg({ chatType: 'group' })), ['slang_lookup', 'knowledge_search', 'web_search', 'context_lookup',
    'memory_recall', 'contact_lookup', 'self_status', 'voice_status']);
  // 非主人：通讯录、日记、朋友圈全部下线
  assert.deepEqual(names(msg({ isMaster: false })), ['slang_lookup', 'knowledge_search', 'web_search', 'context_lookup',
    'memory_recall', 'self_status', 'voice_status']);
  // 非微信通道没有语音
  assert.deepEqual(names(msg({ platform: 'web' })).filter(name => name === 'voice_status'), []);
});

test('memory_recall：宿主注入会话标识，结果只留 3 条且截断', async () => {
  const { bot, calls } = makeBot({ hosts: {
    'memory.recall@1': () => ({ ok: true, items: [
      { text: 'x'.repeat(1200), ts: 111 },
      { text: 'b', ts: 222 }, { text: 'c', ts: 333 }, { text: 'd', ts: 444 },
    ] }),
  } });
  const out = await toolOf(bot, 'memory_recall').execute({ query: '  旧项目  ' }, {});
  assert.deepEqual(calls[0], ['memory.recall@1',
    { platform: 'wechat', chatId: 'wx-1', chatType: 'private', query: '旧项目', limit: 5 }]);
  assert.equal(out.found, 3);
  assert.equal(out.items[0].text.length, 801); // 800 + 省略号
  assert.equal(out.items[0].ts, 111);
});

test('contact_lookup：不回 wxid / 账号目录 / wechatId，没名字的也不拿 wxid 顶替', async () => {
  const { bot } = makeBot({ modules: { contacts: {} }, hosts: {
    'contacts.search@1': () => ({ ok: true, account: 'wxid_self', total: 7, items: [
      { wxid: 'wxid_a', wechatId: 'zhangsan_wx', name: '张三', remark: '老张', isGroup: false, label: '老张' },
      { wxid: 'wxid_noname', name: 'wxid_noname', remark: '', isGroup: false, label: 'wxid_noname' },
    ] }),
  } });
  const out = await toolOf(bot, 'contact_lookup').execute({ query: '老张' }, {});
  const text = JSON.stringify(out);
  assert.doesNotMatch(text, /wxid|zhangsan/);
  assert.equal(out.total, 2, 'total 是命中条数，不是整本通讯录的总数');
  assert.deepEqual(out.items[0], { name: '老张', remark: '老张', isGroup: false });
  assert.deepEqual(out.items[1], { name: '未命名', remark: '', isGroup: false });
});

test('self_status：桥接服务不可用时降级，不把异常抛给模型', async () => {
  const { bot } = makeBot();
  const out = await toolOf(bot, 'self_status').execute({}, {});
  assert.deepEqual(out.bridge, { online: false, reason: 'no_gateway' });
});

test('voice_status：只回开关与音色，不回厂商、模型名和语气指令', async () => {
  const { bot } = makeBot({ hosts: {
    'voice.settings@1': () => ({ config: { Enabled: true, Private: true, Groups: false, Probability: 30,
      Model: 'vendor-model-x', Voice: '晓晓', Instructions: '用撒娇的语气读' } }),
  } });
  const out = await toolOf(bot, 'voice_status').execute({}, {});
  const text = JSON.stringify(out);
  assert.doesNotMatch(text, /vendor-model-x|撒娇/);
  assert.deepEqual(out, { enabled: true, private: true, groups: false, probability: 30, voice: '晓晓' });
});

test('diary_read：没写那天就是 found:false，不编正文', async () => {
  const { bot } = makeBot({ modules: { diary: {} }, hosts: {
    'diary.read@1': () => ({ day: '2026-12-01', text: '', found: false }),
  } });
  assert.deepEqual(await toolOf(bot, 'diary_read').execute({ day: '2026-12-01' }, {}),
    { day: '2026-12-01', found: false });
});

test('moments_read：没有快照时给读取提示，不编动态', async () => {
  const { bot } = makeBot({ modules: { moments: {} }, hosts: {
    'moments.latest@1': () => ({ latest: null }),
  } });
  const out = await toolOf(bot, 'moments_read').execute({}, {});
  assert.equal(out.found, 0);
  assert.match(out.hint, /启动器/);
  assert.equal(out.items, undefined);
});

test('moments_interact：主人没明说就不动手，也不建任务', async () => {
  const { bot, calls } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: true, accountOk: true, account: 'wxid_self' } }),
    'moments.action@1': () => ({ id: 'job-1', status: 'queued' }),
  } });
  const out = await toolOf(bot, 'moments_interact', msg({ text: '你看阿螈最近发的那个' }))
    .execute({ action: 'like', publisher: '阿螈', keyword: '海边' }, {});
  assert.deepEqual({ ok: out.ok, reason: out.reason }, { ok: false, reason: 'needs_master_word' });
  assert.deepEqual(calls, []);
});

test('moments_interact：桥接离线时拒绝，不猜账号', async () => {
  const { bot, calls } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: false, accountOk: false, account: '' } }),
    'moments.action@1': () => ({ id: 'job-1' }),
  } });
  const out = await toolOf(bot, 'moments_interact', msg({ text: '给阿螈那条点个赞' }))
    .execute({ action: 'like', publisher: '阿螈', keyword: '海边' }, {});
  assert.equal(out.reason, 'bridge_offline');
  assert.deepEqual(calls.map(([name]) => name), ['wechat.status@1']);
});

test('moments_interact：主人明说后按原先字段建任务，回执只说未确认', async () => {
  const { bot, calls } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: true, accountOk: true, account: 'wxid_self' } }),
    'moments.action@1': () => ({ id: 'job-9', status: 'queued' }),
  } });
  const out = await toolOf(bot, 'moments_interact', msg({ text: '帮我给阿螈那条评论一句「好看」' }))
    .execute({ action: 'comment', publisher: '阿螈', keyword: '海边', content: '好看' }, {});
  const action = calls.find(([name]) => name === 'moments.action@1')[1];
  assert.deepEqual(action, { action: 'comment', publisher: '阿螈', keyword: '海边',
    content: '好看', replyTo: '', account: 'wxid_self' });
  assert.equal(out.ok, true);
  assert.equal(out.unconfirmed, true);
  assert.equal(out.id, 'job-9');
  assert.doesNotMatch(JSON.stringify(out), /wxid_self/);
});

test('moments_interact：主人说「别点赞」时同样不动手', async () => {
  const { bot, calls } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: true, accountOk: true, account: 'wxid_self' } }),
    'moments.action@1': () => ({ id: 'job-1' }),
  } });
  const out = await toolOf(bot, 'moments_interact', msg({ text: '先别给阿螈点赞' }))
    .execute({ action: 'like', publisher: '阿螈', keyword: '海边' }, {});
  assert.equal(out.reason, 'master_declined');
  assert.deepEqual(calls, []);
});

test('memory_recall：网页会话带 web 前缀，不搜错 wechat 会话', async () => {
  const { bot, calls } = makeBot({ hosts: { 'memory.recall@1': () => ({ ok: true, items: [] }) } });
  await toolOf(bot, 'memory_recall', msg({ platform: 'web', chatId: 'web-1' }))
    .execute({ query: '西湖' }, {});
  assert.equal(calls[0][1].platform, 'web');
  await toolOf(bot, 'memory_recall').execute({ query: '西湖' }, {});
  assert.equal(calls[1][1].platform, 'wechat');
});

test('moments_interact：同一轮重复调用只执行一次', async () => {
  const { bot, calls } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: true, accountOk: true, account: 'wxid_self' } }),
    'moments.action@1': () => ({ id: 'job-1', status: 'queued' }),
  } });
  const tool = toolOf(bot, 'moments_interact', msg({ text: '给阿螈那条点个赞' }));
  const first = await tool.execute({ action: 'like', publisher: '阿螈', keyword: '海边' }, {});
  const second = await tool.execute({ action: 'like', publisher: '阿螈', keyword: '海边' }, {});
  assert.equal(first.ok, true);
  assert.equal(second.reason, 'already_called');
  assert.equal(calls.filter(([name]) => name === 'moments.action@1').length, 1);
});

test('moments_interact：主人说取消赞，模型填 like 时拒绝', async () => {
  const { bot, calls } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: true, accountOk: true, account: 'wxid_self' } }),
    'moments.action@1': () => ({ id: 'job-1' }),
  } });
  const out = await toolOf(bot, 'moments_interact', msg({ text: '取消阿螈的赞' }))
    .execute({ action: 'like', publisher: '阿螈', keyword: '海边' }, {});
  assert.equal(out.reason, 'action_mismatch');
  assert.deepEqual(calls, []);
});

test('moments_interact：评论缺内容、回复缺对象都被参数层挡住', async () => {
  const { bot } = makeBot({ modules: { moments: {} }, hosts: {
    'wechat.status@1': () => ({ bridge: { online: true, accountOk: true, account: 'wxid_self' } }),
  } });
  const tool = toolOf(bot, 'moments_interact', msg({ text: '帮我评论一下' }));
  assert.equal((await tool.execute({ action: 'comment', publisher: '阿螈', keyword: '海边' }, {})).reason, 'missing_content');
  const reply = toolOf(bot, 'moments_interact', msg({ text: '帮我回复阿螈那条评论' }));
  assert.equal((await reply.execute({ action: 'reply', publisher: '阿螈', keyword: '海边', content: '嗯' }, {})).reason, 'missing_reply_to');
});

test('预算：插件-only 仍是 2 次，宿主工具在场放宽到 4，第 5 次被拒', async () => {
  const { bot } = makeBot({ modules: { contacts: {}, diary: {}, moments: {} } });
  assert.equal(budgetFor([{ name: 'plugin_x_y', host: false }]), 2);
  assert.equal(budgetFor(catalog(bot, undefined, msg())), 4);

  const callOne = () => ({ finishReason: 'tool_calls', message: { role: 'assistant', content: null,
    tool_calls: [{ id: 'c' + sent, type: 'function', function: { name: 'ping', arguments: '{}' } }] } });
  let sent = 0, ran = 0;
  const llm = { supportsAgentTools: () => true, async completeAgent() { sent += 1; return callOne(); } };
  const tools = [{ name: 'ping', description: 'p', parameters: { type: 'object', additionalProperties: false, properties: {} },
    execute: () => { ran += 1; return { ok: true }; } }];
  await assert.rejects(runAgentLoop({ llm, tools, maxCalls: 4 }), { code: 'agent_tool_limit' });
  // 4 次真的执行；第 5 次请求已经拿不到工具（tool_choice=none），再要就被拒。
  assert.deepEqual([ran, sent], [4, 5]);
});

test('自述清单与真正下发的工具同源', () => {
  const { bot } = makeBot({ modules: { contacts: {}, diary: {}, moments: {} } });
  const tools = catalog(bot, undefined, msg());
  const block = brief(bot, msg());
  for (const tool of tools) assert.ok(block.includes(tool.brief), '清单里缺：' + tool.name);
  assert.equal(block.split('\n').filter(row => row.startsWith('- ')).length,
    tools.length + 0, '每条工具一行，不多不少');
  assert.match(block, /一轮最多调用 4 次/);
  // 动作类要标出来，免得她把「点个赞」当查询
  assert.match(block, /动作类/);
  // 群里看不到朋友圈，清单也不能出现
  const groupBlock = brief(bot, msg({ chatType: 'group' }));
  assert.ok(!groupBlock.includes('朋友圈'));
});
