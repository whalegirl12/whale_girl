'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { Readable } = require('node:stream');

const { DeepSeekClient } = require('../src/llm/client');
const { createChatAgentClient } = require('../src/pipeline/chatAgentClient');
const { runAgentLoop } = require('../src/pipeline/agentLoop');

const FINAL = '查好了，这是最终回答。';
const QUERY_PARAMETERS = {
  type: 'object',
  properties: {
    q: { type: 'string', minLength: 1, maxLength: 80 },
    limit: { type: 'integer', minimum: 1, maximum: 10 },
  },
  required: ['q'],
  additionalProperties: false,
};

const TOOL_SPECS = [
  {
    name: 'plugin_gengwiki_get_meme',
    args: { slug: 'fixture-meme' },
    parameters: {
      type: 'object',
      properties: { slug: { type: 'string', minLength: 1, maxLength: 160 } },
      required: ['slug'],
      additionalProperties: false,
    },
  },
  {
    name: 'plugin_gengwiki_search_memes',
    args: { q: '破防', limit: 3 },
    parameters: QUERY_PARAMETERS,
  },
  {
    name: 'plugin_gengwiki-companion_get_person',
    args: { name: '合成人物' },
    parameters: {
      type: 'object',
      properties: { name: { type: 'string', minLength: 1, maxLength: 160 } },
      required: ['name'],
      additionalProperties: false,
    },
  },
  {
    name: 'plugin_gengwiki-companion_get_persona',
    args: { mode: 'current' },
    parameters: {
      type: 'object',
      properties: { mode: { type: 'string', maxLength: 7, enum: ['current'] } },
      additionalProperties: false,
    },
  },
  {
    name: 'plugin_gengwiki-companion_search_people',
    args: { q: '合成人物', limit: 2 },
    parameters: QUERY_PARAMETERS,
  },
  {
    name: 'plugin_gengwiki-companion_search_stickers',
    args: { q: '开心', limit: 4 },
    parameters: QUERY_PARAMETERS,
  },
];

function makeClient(replies, deepseek = {}) {
  const client = new DeepSeekClient({
    logger: null,
    config: {
      provider: 'deepseek',
      deepseek: {
        apiKey: 'mock-model-key',
        baseUrl: 'https://api.deepseek.com',
        model: 'deepseek-flash',
        ...deepseek,
      },
      paths: {},
      env: {},
    },
  });
  client._caps = {};

  const requests = [];
  client._post = async (url, { body, signal }) => {
    const index = requests.length;
    assert.ok(index < replies.length, 'unexpected extra HTTP request');
    requests.push({ url: url.href, payload: JSON.parse(body), signal });
    const raw = JSON.stringify({
      choices: [{ finish_reason: 'stop', message: { role: 'assistant', content: replies[index] } }],
      usage: { prompt_tokens: 10, completion_tokens: 5 },
    });
    const res = Object.assign(Readable.from([Buffer.from(raw)]), { statusCode: 200 });
    return { req: { destroy() {} }, res };
  };
  return { client, requests };
}

function wikiTools() {
  const calls = [];
  const tools = TOOL_SPECS.map(spec => ({
    name: spec.name,
    description: '查询梗 Wiki 的只读资料',
    parameters: spec.parameters,
    execute(args) {
      calls.push({ name: spec.name, args });
      return { ok: true, tool: spec.name };
    },
  }));
  return { tools, calls };
}

function toolRequest(spec, format = 'compact') {
  const value = { action: 'call_tools', calls: [{ name: spec.name, arguments: spec.args }] };
  if (format === 'pretty') return JSON.stringify(value, null, 2);
  if (format === 'fenced') return '```json\n' + JSON.stringify(value) + '\n```';
  return JSON.stringify(value);
}

async function runTextAgent(callText, options = {}) {
  const { client, requests } = makeClient([callText, options.finalText ?? FINAL]);
  const agent = createChatAgentClient(client, {});
  assert.notEqual(agent, client, '测试必须走文本 JSON 工具协议');
  const { tools, calls } = wikiTools();
  const answer = await runAgentLoop({
    llm: agent,
    system: '测试系统',
    turns: [{ role: 'user', content: '查一下这个梗。' }],
    tools,
  });
  return { answer, requests, calls };
}

async function assertSingleToolRun(spec, callText) {
  const { answer, requests, calls } = await runTextAgent(callText);
  assert.equal(answer, FINAL);
  assert.equal(requests.length, 2, '工具调用和最终回答各用一次请求，不能插入隐藏重试');
  assert.deepEqual(calls, [{ name: spec.name, args: spec.args }], '选中的工具必须且只执行一次');
  assert.equal(requests[0].payload.tools, undefined, '文本工具协议不能混入原生 function tools');

  const continuation = requests[1].payload.messages.at(-1);
  assert.match(continuation.content, /只读工具返回 text_tool_1/, '第二次请求必须带工具返回，而非重试首请求');
  assert.ok(continuation.content.includes(JSON.stringify({ ok: true, tool: spec.name })));
}

test('梗 Wiki 两插件的六个工具：紧凑 JSON 首请求直接执行一次', async t => {
  for (const spec of TOOL_SPECS) {
    await t.test(spec.name, () => assertSingleToolRun(spec, toolRequest(spec)));
  }
});

test('格式化和代码围栏内的合法工具 JSON 同样直接执行', async t => {
  const spec = TOOL_SPECS.find(item => item.name === 'plugin_gengwiki_search_memes');
  for (const [label, format] of [['多行格式化', 'pretty'], ['Markdown 围栏', 'fenced']]) {
    await t.test(label, () => assertSingleToolRun(spec, toolRequest(spec, format)));
  }
});

test('普通聊天仍会识别跑飞正文并用保守参数重试', async () => {
  const degenerate = '这段普通聊天回复完全没有标点也没有正常停顿只是一直重复相同的内容'.repeat(3);
  const { client, requests } = makeClient([degenerate, '重新组织后的正常回复。'], {
    temperature: 1.3,
    frequencyPenalty: 0.5,
    presencePenalty: 0.4,
    maxTokens: 320,
  });
  const answer = await client.complete({
    system: '普通聊天',
    turns: [{ role: 'user', content: '聊一会儿。' }],
    purpose: 'chat',
  });

  assert.equal(answer, '重新组织后的正常回复。');
  assert.equal(requests.length, 2);
  const [first, retry] = requests.map(request => request.payload);
  assert.equal(first.temperature, 1.3);
  assert.equal(first.frequency_penalty, 0.5);
  assert.equal(first.presence_penalty, 0.4);
  assert.ok(retry.temperature <= 0.7);
  assert.equal('frequency_penalty' in retry, false);
  assert.equal('presence_penalty' in retry, false);
  assert.ok(retry.max_tokens >= 900);
});


const weatherRequest = '<｜DSML｜calls>\n<｜DSML｜invoke name="context_lookup"><｜DSML｜parameter name="kind" string="true">weather</｜DSML｜parameter><｜DSML｜parameter name="city" string="true">杭州</｜DSML｜parameter></｜DSML｜invoke></｜DSML｜calls>';

for (const native of [false, true]) test(`DSML weather requests use the validated tool loop, native=${native}`, async () => {
  let steps = 0;
  const calls = [];
  const raw = { finishReason: 'stop', message: { role: 'assistant', content: weatherRequest } };
  const llm = native ? {
    supportsAgentTools: () => true,
    async completeAgent() { return ++steps === 1 ? raw : { finishReason: 'stop', message: { role: 'assistant', content: FINAL } }; },
  } : createChatAgentClient(makeClient([weatherRequest, FINAL]).client);
  const answer = await runAgentLoop({ llm, turns: [], tools: [{
    name: 'context_lookup', description: '天气',
    parameters: { type: 'object', properties: { kind: { type: 'string', enum: ['weather'] }, city: { type: 'string' } }, required: ['kind'], additionalProperties: false },
    execute(args) { calls.push(args); return { weather: '晴' }; },
  }] });
  assert.equal(answer, FINAL);
  assert.deepEqual(calls, [{ kind: 'weather', city: '杭州' }]);
});

test('incomplete, malformed, unknown and unapproved DSML never execute or leak control markup', async t => {
  for (const [label, content] of [
    ['reported truncation', '<｜DSML｜ calls>\n<｜DSML｜ invoke name="context_lookup"> <｜DSML｜ parameter name="kind" string="true">weather</｜DSML｜ parame ✨'],
    ['trailing text', weatherRequest + ' ✨'],
    ['unknown tool', weatherRequest.replace('context_lookup', 'missing')],
    ['duplicate parameter', weatherRequest.replace('</｜DSML｜invoke>', '<｜DSML｜parameter name="kind" string="true">time</｜DSML｜parameter></｜DSML｜invoke>')],
    ['bad value', weatherRequest.replace('string="true">weather', 'string="false">weather')],
    ['JSON format', weatherRequest.replace('string="true">weather', 'string="false">"weather"')],
  ]) await t.test(label, async () => {
    const { client } = makeClient([content]);
    await assert.rejects(runAgentLoop({ llm: createChatAgentClient(client), turns: [], tools: [] }), error => {
      assert.match(error.code, /^agent_/);
      assert.doesNotMatch(error.userMessage, /DSML|weather|context_lookup/);
      return true;
    });
  });
});
