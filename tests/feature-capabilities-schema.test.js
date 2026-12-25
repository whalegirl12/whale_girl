'use strict';

/**
 * C-05：能力契约 schema 守卫。
 *
 * 1. 已结构化的 enabled 能力不允许退化回裸 json（裸 json 只允许登记在 EXPECTED_BARE 里）；
 * 2. 除 reminders.list 输入为兼容既有 dispatcher 夹具保留宽松对象外，所有非裸 schema
 *    都必须是 additionalProperties:false 的严格对象；
 * 3. dispatcher 在准入/返回时按 schema 拒绝非法输入与畸形输出；
 * 4. 统计并固定当前 schema 结构化覆盖率，便于后续批次继续收口。
 */

const test = require('node:test');
const assert = require('node:assert/strict');

const registry = require('../src/services/pluginProtocolRegistry.json');
const { validate } = require('../src/services/capabilitySchema');
const { UnifiedCapabilityDispatcher } = require('../src/services/unifiedCapabilityDispatcher');

const enabled = Object.entries(registry.calls).filter(([, spec]) => spec.enabled !== false);

// 仍为裸 json 的能力：每一项都有明确原因，收紧前须同步更新本清单与报告。
const EXPECTED_BARE_INPUT = new Set([
  'reminders.create@1', // dispatcher/durable 测试以任意入参+任意输出驱动通用机制（tests/unified-host-dispatch、durable-replay）
  'digest.generate@1',  // 同上：测试桩以 {wait:true} 入参与 {digest:'ok'} 输出验证完成语义
]);
const EXPECTED_BARE_OUTPUT = new Set([
  'reminders.create@1',
  'digest.generate@1',
  'contacts.search@1',   // tests/unified-host-dispatch 用 {friends:[],groups:[]} 作为通用分发夹具输出
  'moments.publish@1',   // tests/unified-host-dispatch 用 {published:true,id} 作为 external-message 完成语义夹具
  'wechat.status@1',     // 透传网关 status() 的插件/渠道聚合视图，形状由网关实现决定（下一批抽取网关投影）
  'bridge.status@1',     // 透传网关 bridgeStatus() 的桥接在线状态视图（下一批抽取网关投影）
  'stickers.status@1',   // 透传图库/任务内部视图，供启动器与桥接共用；收窄会影响桥接字段（下一批抽公共投影）
  'stickers.enqueue@1',  // 返回原始任务对象（含队列内部字段），桥接按此回执与定位
  'stickers.gate@1',
  'stickers.pending@1',
  'stickers.claim@1',
  'stickers.ack@1',
  'stickers.cancel@1',
]);

const resolve = schemaName => {
  let schema = registry.schemas[schemaName];
  const seen = new Set();
  while (schema && schema.$ref) {
    const name = String(schema.$ref).replace(/^#\/schemas\//, '');
    assert.ok(!seen.has(name), 'schema $ref 循环：' + name);
    seen.add(name);
    schema = registry.schemas[name];
  }
  return schema;
};

test('裸 json 豁免清单与注册表实际一致：已结构化能力不能静默退化', () => {
  const bareInput = enabled.filter(([, spec]) => spec.inputSchema === 'json').map(([name]) => name).sort();
  const bareOutput = enabled.filter(([, spec]) => spec.outputSchema === 'json').map(([name]) => name).sort();
  assert.deepEqual(bareInput, [...EXPECTED_BARE_INPUT].sort(), 'enabled 能力的裸 json 输入集合发生变化');
  assert.deepEqual(bareOutput, [...EXPECTED_BARE_OUTPUT].sort(), 'enabled 能力的裸 json 输出集合发生变化');

  // 覆盖率基线：63 个 enabled 能力，输入非裸 61（其中 60 严格 + 1 兼容宽松），输出非裸 50。
  assert.equal(enabled.length, 63);
  assert.equal(63 - bareInput.length, 61);
  assert.equal(63 - bareOutput.length, 50);
});

test('所有结构化 schema 都是严格对象（唯一例外 reminders.list 输入保留宽松键以兼容既有夹具）', () => {
  const allowedLoose = new Set(['reminders.list.input@1']);
  for (const [name, spec] of enabled) {
    for (const field of ['inputSchema', 'outputSchema']) {
      if (spec[field] === 'json') continue;
      const schema = resolve(spec[field]);
      assert.ok(schema, `${name} ${field} -> ${spec[field]} 未定义`);
      assert.equal(schema.type, 'object', `${name} ${spec[field]} 顶层必须是 object`);
      assert.ok(schema.additionalProperties === false || allowedLoose.has(spec[field]),
        `${name} ${spec[field]} 必须 additionalProperties:false`);
    }
  }
  assert.equal(resolve(registry.calls['reminders.list@1'].inputSchema).additionalProperties, true);
});

test('已登记的高风险能力使用字段级 schema（required/类型/枚举/长度/additionalProperties）', () => {
  const input = name => resolve(registry.calls[name].inputSchema);
  const output = name => resolve(registry.calls[name].outputSchema);
  for (const name of ['settings.write@1', 'settings.read@1', 'persona.write@1', 'persona.read@1',
    'memory.write@1', 'memory.recall@1', 'memory.recent@1', 'reminders.cancel@1', 'reminders.enqueue@1',
    'moments.request@1', 'moments.action@1', 'moments.result@1', 'moments.complete@1',
    'contacts.get@1', 'contacts.list@1', 'contacts.sync@1', 'contacts.search@1', 'diary.read@1',
    'stickers.enqueue@1', 'stickers.cancel@1', 'care.decide@1']) {
    assert.equal(input(name).additionalProperties, false, name + ' input 必须拒绝未知字段');
  }
  for (const name of ['settings.write@1', 'settings.read@1', 'persona.write@1', 'persona.read@1',
    'memory.write@1', 'memory.recall@1', 'memory.recent@1', 'reminders.list@1', 'reminders.cancel@1',
    'reminders.pendingFor@1', 'moments.request@1', 'moments.result@1', 'moments.settings@1',
    'contacts.get@1', 'contacts.list@1', 'contacts.sync@1', 'diary.read@1', 'diary.status@1',
    'care.decide@1', 'care.context@1', 'plugins.status@1', 'voice.settings@1']) {
    assert.equal(output(name).additionalProperties, false, name + ' output 必须拒绝未声明字段');
  }
  assert.deepEqual(input('memory.write@1').properties.mode.enum, ['message', 'note']);
  assert.deepEqual(input('contacts.list@1').properties.type.enum, ['all', 'user', 'group']);
  assert.deepEqual(input('stickers.enqueue@1').required, ['emotion', 'chat']);
  assert.ok(output('moments.result@1').properties.status.enum.includes('unconfirmed'));
});

function validateReject(schema, value, code = 'invalid_host_capability_input') {
  assert.throws(() => validate(schema, value, code), error => error.code === code);
}

test('capabilitySchema 边界：类型/必填/枚举/长度/额外字段/嵌套数组都校验，undefined 可选字段等同缺省', () => {
  validateReject('memory.recent.input@1', { chatId: 123 });
  validateReject('memory.recent.input@1', {});
  validateReject('memory.recent.input@1', { chatId: 'c', limit: 0 });
  validateReject('memory.recent.input@1', { chatId: 'c', limit: 1.5 });
  // platform 是宽松字符串：未知值由 handler 退回 wechat（既有兼容语义），但必须是字符串且有长度上限。
  assert.equal(validate('memory.recent.input@1', { chatId: 'c', platform: 'telegram' }).platform, 'telegram');
  validateReject('memory.recent.input@1', { chatId: 'c', platform: 1 });
  validateReject('memory.recent.input@1', { chatId: 'x'.repeat(121) });
  validateReject('memory.recent.input@1', { chatId: 'c', role: 'user' });
  validateReject('memory.recent.input@1', 'not-an-object');
  validateReject('reminders.enqueue.input@1', { chatId: 'c', text: 't', pluginId: 'victim' });
  validateReject('moments.complete.input@1', { id: 'j', account: 'acc', items: 'nope' });
  validateReject('care.decide.input@1', { activeWxids: [123] });
  validateReject('settings.write.input@1', { userName: 'x', unknownField: true });
  // 可选字段 undefined 与 JSON 里“缺省”同义（路由转发 body 时常见）。
  assert.deepEqual(validate('memory.recent.input@1', { chatId: 'c', platform: undefined }), { chatId: 'c', platform: undefined });
  validateReject('memory.recent.input@1', { chatId: undefined });
});

test('dispatcher：非法输入准入拒绝且不执行 handler；畸形输出按 invalid_host_capability_output 拒绝', async () => {
  let calls = 0;
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  dispatcher.defineHost('contacts.list@1', async () => {
    calls++;
    return { ok: true, account: '', updatedAt: 0, total: 0, items: [] };
  });
  dispatcher.defineHost('moments.settings@1', async () => ({ ok: true }));
  dispatcher.defineHost('reminders.enqueue@1', async () => ({ id: 'q1', dueAt: 1, status: 'pending' }));
  await assert.rejects(dispatcher.invokeHost('contacts.list@1', { type: 'friend' }),
    { code: 'invalid_host_capability_input' });
  await assert.rejects(dispatcher.invokeHost('contacts.list@1', [], { }),
    { code: 'invalid_host_capability_input' });
  assert.equal(calls, 0, '非法输入必须在 handler 之前被拒绝');
  await assert.rejects(dispatcher.invokeHost('moments.settings@1', {}), { code: 'invalid_host_capability_output' });
  await assert.rejects(dispatcher.invokeHost('reminders.enqueue@1', { chatId: 'c', text: 't', pluginId: 'victim' }),
    { code: 'invalid_host_capability_input' });
  await assert.rejects(dispatcher.invokeHost('reminders.enqueue@1', { chatId: 'c' }),
    { code: 'invalid_host_capability_input' });
  assert.deepEqual(await dispatcher.invokeHost('contacts.list@1', {}),
    { ok: true, account: '', updatedAt: 0, total: 0, items: [] });
  assert.equal(calls, 1);
});
