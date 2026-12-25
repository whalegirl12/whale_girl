'use strict';

/**
 * KCOMM-P2-02 契约验证：幂等缓存与关闭闸门只在进程内有效。
 *
 * 这里不引入持久幂等，只用两个 dispatcher 实例模拟「重启后的新进程」并固定三件事：
 *   1) 同一实例内，同一业务键的成功写结果会被复用（进程内保证）；
 *   2) 新实例没有旧幂等缓存，同一业务键会再次执行 handler（不跨进程）；
 *   3) 关闭闸门只关当前实例，运行中 handler 允许收尾，新实例照常接收调用。
 * 另用持久任务存储验证：副作用已产生但记录尚未移除/结果未知时，重启重放会再次执行 handler，
 * 这正是文档要求「外部动作必须定义领域回执和未知结果语义」的原因。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { UnifiedCapabilityDispatcher } = require('../src/services/unifiedCapabilityDispatcher');
const { createDurableStore } = require('../src/services/durableStore');

function dispatcherWithCounter(counter) {
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  dispatcher.defineHost('pat.ack@1', async () => {
    counter.runs += 1;
    return { ok: true, settled: true };
  });
  return dispatcher;
}

test('幂等缓存是进程内的：同实例同键复用一次，新实例（模拟重启）同键会再次执行', async () => {
  const counter = { runs: 0 };
  const first = dispatcherWithCounter(counter);
  const input = { patId: 'pat-1', ok: true, reason: '宿主内部调用' };

  const once = await first.invokeHost('pat.ack@1', input, { idempotencyKey: 'op-1' });
  const twice = await first.invokeHost('pat.ack@1', input, { idempotencyKey: 'op-1' });
  assert.deepEqual(twice, once);
  assert.equal(counter.runs, 1, '同一 dispatcher 内同键不得重复执行 handler');
  assert.equal(first.hostStats()['pat.ack@1'].idempotentHit, 1);

  // 进程重启/崩溃后内存缓存不存在：同一业务键再来，host 能力会再次执行。
  const second = dispatcherWithCounter(counter);
  const afterRestart = await second.invokeHost('pat.ack@1', input, { idempotencyKey: 'op-1' });
  assert.deepEqual(afterRestart, once);
  assert.equal(counter.runs, 2, '幂等缓存不跨进程：重启后同一键必须由领域幂等/回执自行兜底');
  assert.equal(second.hostStats()['pat.ack@1'].idempotentHit, 0);
});

test('失败结果不缓存：handler 抛错后同一键重试会再次执行，成功后才复用', async () => {
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  let runs = 0;
  dispatcher.defineHost('pat.ack@1', async () => {
    runs += 1;
    if (runs === 1) throw Object.assign(new Error('synthetic failure'), { code: 'capability_timeout' });
    return { ok: true, settled: true };
  });
  const input = { patId: 'pat-2', ok: true };
  await assert.rejects(dispatcher.invokeHost('pat.ack@1', input, { idempotencyKey: 'op-retry' }),
    { code: 'capability_timeout' });
  const retried = await dispatcher.invokeHost('pat.ack@1', input, { idempotencyKey: 'op-retry' });
  assert.deepEqual(retried, { ok: true, settled: true });
  assert.equal(runs, 2, '未知/失败结果不写入幂等缓存，重试会再次执行 handler');
  const cached = await dispatcher.invokeHost('pat.ack@1', input, { idempotencyKey: 'op-retry' });
  assert.deepEqual(cached, retried);
  assert.equal(runs, 2, '确认成功后才复用');
});

test('关闭闸门只关当前 dispatcher 实例：在途收尾、新调用拒绝，新实例照常接收', async () => {
  const first = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  let entered = 0;
  first.defineHost('pat.ack@1', async () => { entered += 1; await gate; return { ok: true, settled: true }; });
  const running = first.invokeHost('pat.ack@1', { patId: 'pat-3', ok: true });
  while (!entered) await new Promise(resolve => setImmediate(resolve));

  const closing = first.closeAndDrain();
  let drained = false;
  closing.then(() => { drained = true; });
  await assert.rejects(first.invokeHost('pat.ack@1', { patId: 'pat-4', ok: true }), { code: 'capability_shutdown' });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(drained, false, '运行中的 handler 允许收尾，drain 必须等它');
  release();
  assert.deepEqual(await running, { ok: true, settled: true });
  await closing;
  assert.equal(drained, true);
  await assert.rejects(first.invokeHost('pat.ack@1', { patId: 'pat-5', ok: true }), { code: 'capability_shutdown' });

  // 新进程/新 dispatcher 没有旧进程的关闭记忆：启动流程负责决定是否开始接收业务。
  const second = dispatcherWithCounter({ runs: 0 });
  assert.deepEqual(await second.invokeHost('pat.ack@1', { patId: 'pat-6', ok: true }),
    { ok: true, settled: true });
});

test('持久任务在副作用后结果未知：可重试错误保留记录，重启重放会再次执行 handler', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-process-local-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  const store = createDurableStore({ file: path.join(dir, 'host-tasks.jsonl') });
  let sideEffects = 0;

  const run1 = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  run1.attachDurableStore(store);
  run1.defineHost('reminders.create@1', async () => {
    sideEffects += 1;
    // 模拟：外部副作用已经发生，但结果未知（超时/崩溃前未能确认成功并移除记录）。
    throw Object.assign(new Error('synthetic unknown outcome'), { code: 'capability_timeout' });
  });
  await assert.rejects(run1.submitDurable('reminders.create@1', { text: 'x' }, { key: 'op-durable' }),
    { code: 'capability_timeout' });
  assert.equal(sideEffects, 1);
  assert.equal(store.load().length, 1, '结果未知的可重试错误保留持久记录，等待下次启动重放');

  // 模拟重启：新 dispatcher 没有旧幂等缓存，持久记录被串行重放 → handler 再次执行。
  const run2 = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  run2.attachDurableStore(store);
  run2.defineHost('reminders.create@1', async () => { sideEffects += 1; return { ok: true }; });
  const summary = await run2.replayDurable();
  assert.deepEqual(summary, { replayed: 1, dropped: 0, kept: 0 });
  assert.equal(sideEffects, 2, '崩溃/未知结果跨进程只能靠领域幂等与回执，不能指望进程内缓存');
  assert.deepEqual(store.load(), [], '重放成功后记录才会移除');
});
