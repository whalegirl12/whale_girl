'use strict';

/**
 * C-07 / M-13：插件任务管理能力的归属语义。
 *
 * 契约（最小权限）：reminders.list/cancel 与 moments.result 对插件调用只暴露/操作
 * 同一安装、同一 epoch、同一授权代次创建的任务；宿主调用（plugin=null）保留全量视图。
 * reminders.enqueue 不接受来自 input 的归属字段，只冻结宿主传入的 plugin 快照。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { ReminderService } = require('../src/services/reminderService');
const { MomentsService } = require('../src/services/moments');
const { MomentsPublisher } = require('../src/services/momentsPublisher');
const { UnifiedCapabilityDispatcher } = require('../src/services/unifiedCapabilityDispatcher');
const { createFeatureCapabilities } = require('../src/services/features');
const { isPluginTaskAuthorized } = require('../src/services/pluginTaskAuthorization');

const HASH_A = 'a'.repeat(64);
const HASH_B = 'b'.repeat(64);
const REMINDER_CALLS = ['reminders.create@1', 'reminders.list@1', 'reminders.cancel@1'];
const MOMENT_CALLS = ['moments.request@1', 'moments.result@1', 'moments.action@1', 'moments.publish@1'];

function flow(id, { hash = HASH_A, epoch = 'epoch-1', authRevision = 'auth-1', calls = REMINDER_CALLS } = {}) {
  return { id, packageHash: hash, epoch, authRevision, calls: calls.slice() };
}

function tempDir(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-cap-owner-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  return dir;
}

function reminderFixture(t) {
  const dir = tempDir(t);
  const config = { paths: { dataDir: dir }, reminder: { enabled: true } };
  const reminders = new ReminderService(config, { now: () => Date.now() });
  const plugins = { enabled: () => true, isApproved: () => true };
  reminders.pluginAllowed = (item, callName) => isPluginTaskAuthorized(plugins, item, callName || item.pluginCall);
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins });
  const runtime = { config, reminders };
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  return { dispatcher, reminders, runtime };
}

test('reminders.list@1：插件只看到本人本代次的提醒，宿主仍看全量', async t => {
  const { dispatcher, reminders } = reminderFixture(t);
  const a = flow('plugin-a');
  const b = flow('plugin-b', { hash: HASH_B, epoch: 'epoch-b' });
  const dueAt = Date.now() + 600000;

  const user = reminders.add({ wxid: 'wxid_user', text: '用户自己的提醒', at: dueAt });
  const createdA = await dispatcher.invokeHost('reminders.create@1',
    { chatId: 'wxid_a', text: 'A 的提醒', at: dueAt }, { plugin: a });
  const createdB = await dispatcher.invokeHost('reminders.create@1',
    { chatId: 'wxid_b', text: 'B 的提醒', at: dueAt }, { plugin: b });

  const host = await dispatcher.invokeHost('reminders.list@1', {});
  assert.deepEqual(new Set(host.reminders.map(row => row.id)), new Set([user.id, createdA.id, createdB.id]));

  const listedA = await dispatcher.invokeHost('reminders.list@1', {}, { plugin: a });
  assert.deepEqual(listedA.reminders.map(row => row.id), [createdA.id]);
  assert.deepEqual(Object.keys(listedA.reminders[0]).sort(), ['chatId', 'dueAt', 'id', 'status', 'text']);

  // 同 id/hash/epoch 但授权代次不同：上一代任务不再可见。
  const nextAuth = flow('plugin-a', { authRevision: 'auth-2' });
  assert.deepEqual((await dispatcher.invokeHost('reminders.list@1', {}, { plugin: nextAuth })).reminders, []);

  assert.equal(reminders.cancel(createdA.id).ok, true, 'cleanup');
  assert.equal(reminders.cancel(createdB.id).ok, true, 'cleanup');
  assert.equal(reminders.cancel(user.id).ok, true, 'cleanup');
});

test('reminders.cancel@1：不能取消用户或其他插件/旧代次的提醒，本人提醒仍可取消', async t => {
  const { dispatcher, reminders } = reminderFixture(t);
  const a = flow('plugin-a');
  const b = flow('plugin-b', { hash: HASH_B, epoch: 'epoch-b' });
  const dueAt = Date.now() + 600000;
  const user = reminders.add({ wxid: 'wxid_user', text: '用户自己的提醒', at: dueAt });
  const createdA = await dispatcher.invokeHost('reminders.create@1',
    { chatId: 'wxid_a', text: 'A 的提醒', at: dueAt }, { plugin: a });
  const createdB = await dispatcher.invokeHost('reminders.create@1',
    { chatId: 'wxid_b', text: 'B 的提醒', at: dueAt }, { plugin: b });

  for (const target of [user.id, createdB.id, 'missing-id']) {
    await assert.rejects(dispatcher.invokeHost('reminders.cancel@1', { id: target }, { plugin: a }),
      error => error.code === 'reminder_not_found', target);
  }
  assert.equal(reminders.items.find(row => row.id === createdB.id).status, 'pending');
  assert.equal(reminders.items.find(row => row.id === user.id).status, 'pending');

  // 新授权代次不能取消旧代次的本人提醒。
  const nextAuth = flow('plugin-a', { authRevision: 'auth-2' });
  await assert.rejects(dispatcher.invokeHost('reminders.cancel@1', { id: createdA.id }, { plugin: nextAuth }),
    error => error.code === 'reminder_not_found');
  assert.equal(reminders.items.find(row => row.id === createdA.id).status, 'pending');

  assert.deepEqual(await dispatcher.invokeHost('reminders.cancel@1', { id: createdA.id }, { plugin: a }),
    { ok: true, id: createdA.id });
  assert.equal(reminders.items.find(row => row.id === createdA.id).status, 'cancelled');

  // 宿主调用仍是全量管理权。
  assert.deepEqual(await dispatcher.invokeHost('reminders.cancel@1', { id: createdB.id }), { ok: true, id: createdB.id });
  assert.deepEqual(await dispatcher.invokeHost('reminders.cancel@1', { id: user.id }), { ok: true, id: user.id });
});

test('reminders.enqueue@1：归属只取 plugin 快照，input 里的 pluginId/pluginHash 被忽略', t => {
  const { reminders, runtime } = reminderFixture(t);
  const handlers = createFeatureCapabilities(runtime);
  const enqueueCalls = [...REMINDER_CALLS, 'reminders.enqueue@1'];
  const a = flow('plugin-a', { calls: enqueueCalls });

  const fromPlugin = handlers['reminders.enqueue@1']({
    chatId: 'wxid_x', text: '插件入队', kind: 'diary', delivery: 'text',
    pluginId: 'victim-plugin', pluginHash: 'f'.repeat(64),
  }, a);
  const pluginItem = reminders.items.find(row => row.id === fromPlugin.id);
  assert.equal(pluginItem.pluginId, 'plugin-a');
  assert.equal(pluginItem.pluginHash, HASH_A);
  assert.equal(pluginItem.pluginEpoch, 'epoch-1');
  assert.equal(pluginItem.pluginAuthRevision, 'auth-1');
  assert.equal(pluginItem.pluginCall, 'reminders.enqueue@1');
  assert.deepEqual(pluginItem.pluginCalls, enqueueCalls);
  assert.equal(pluginItem.kind, 'plugin', '插件入队必须走 plugin 类型，不能伪装成 diary');

  // 没有插件上下文时绝不从入参接受归属，保持宿主自身消息语义。
  const host = handlers['reminders.enqueue@1']({
    chatId: 'wxid_y', text: '宿主入队', kind: 'diary', pluginId: 'victim-plugin', pluginHash: 'f'.repeat(64),
  });
  const hostItem = reminders.items.find(row => row.id === host.id);
  assert.equal(hostItem.pluginId, undefined);
  assert.equal(hostItem.pluginHash, undefined);
  assert.equal(hostItem.kind, 'diary');

  // 畸形插件快照直接拒绝，不能静默写入无归属任务。
  assert.throws(() => handlers['reminders.enqueue@1']({ chatId: 'wxid_z', text: 'x' }, { id: 'broken' }),
    error => error.code === 'grant_revoked');
});

function momentsFixture(t) {
  const dir = tempDir(t);
  const config = {
    root: dir, paths: { dataDir: dir },
    moments: {
      autoLike: true, autoLikeMaxPerDay: 3, autoReadEveryHours: 6,
      publishFeatureEnabled: true, publishEnabled: false, publishIntervalHours: 6, publishMaxPerDay: 1,
    },
  };
  const bridge = { accountOk: true, account: 'acc' };
  const gateway = { bridge, bridgeStatus: () => ({ online: true }) };
  const moments = new MomentsService({ dir: path.join(dir, 'moments'), config });
  const publisher = new MomentsPublisher({ config, store: { sessions: new Map(), messages: () => [] }, llm: { isMock: false, complete: async () => null } });
  const plugins = { enabled: () => true, isApproved: () => true };
  moments.pluginAllowed = (item, callName) => isPluginTaskAuthorized(plugins, item, callName || item.pluginCall);
  publisher.pluginAllowed = moments.pluginAllowed;
  const runtime = { config, moments, momentsPublisher: publisher, gateways: new Map([['wechat', gateway]]), store: { sessions: new Map(), messages: () => [] } };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  return { dispatcher, moments, publisher };
}

test('moments.result@1：插件只能查本人本代次任务，宿主与其他插件口径正确', async t => {
  const { dispatcher, moments } = momentsFixture(t);
  const aFlow = { id: 'moments-a', packageHash: HASH_A, epoch: 'epoch-1', authRevision: 'auth-1', calls: MOMENT_CALLS };
  const bFlow = { id: 'moments-b', packageHash: HASH_B, epoch: 'epoch-b', authRevision: 'auth-b', calls: MOMENT_CALLS };

  const job = await dispatcher.invokeHost('moments.request@1', { limit: 2 }, { plugin: aFlow });
  assert.equal(job.status, 'queued');
  assert.equal(moments.job.pluginId, 'moments-a');

  // 本人当前代次可读；宿主（plugin=null）保持全量管理视图。
  assert.equal((await dispatcher.invokeHost('moments.result@1', { id: job.id }, { plugin: aFlow })).id, job.id);
  assert.equal((await dispatcher.invokeHost('moments.result@1', { id: job.id })).id, job.id);

  // 其他插件、同 id/hash/epoch 的下一授权代次、以及不存在的 id 一律同一 not_found。
  const nextAuth = { ...aFlow, authRevision: 'auth-2' };
  for (const caller of [bFlow, nextAuth]) {
    await assert.rejects(dispatcher.invokeHost('moments.result@1', { id: job.id }, { plugin: caller }),
      error => error.code === 'moments_task_not_found' && error.statusCode === 404);
  }

  // 其他插件不能通过「猜测」别人的 id 获得结果；宿主创建的任务对插件同样不可见。
  moments.job = null;
  const hostJob = await dispatcher.invokeHost('moments.request@1', { limit: 1 });
  assert.equal(moments.job.pluginId, undefined);
  await assert.rejects(dispatcher.invokeHost('moments.result@1', { id: hostJob.id }, { plugin: aFlow }),
    error => error.code === 'moments_task_not_found');
  await assert.rejects(dispatcher.invokeHost('moments.result@1', { id: 'no-such-job' }, { plugin: aFlow }),
    error => error.code === 'moments_task_not_found');
  // 宿主仍可读宿主任务。
  assert.equal((await dispatcher.invokeHost('moments.result@1', { id: hostJob.id })).id, hostJob.id);
});
