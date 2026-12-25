'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8');

test('the installer ships the offline converter and import entry points', () => {
  const installer = read('installer/whale.iss');
  for (const entry of ['scripts\\migrate-memory.js', 'scripts\\migrate\\import-4.0.js']) {
    assert.ok(installer.includes(entry), entry);
  }
});

test('server and offline migration share one data-directory lock with crash-safe recovery', () => {
  const server = read('server.js');
  assert.match(server, /dataLock\.acquire\(\{ dataDir, purpose: 'server' \}\)/);
  assert.match(server, /const teardown = \(\) => \{/, '启动失败与正常关闭共用 teardown');
  assert.match(server, /if \(closePromise\) return closePromise;/, '并发关闭共享完成态');
  assert.match(server, /for \(const resource of remaining\)/, '关闭错误隔离后仍继续清理资源');
  assert.match(server, /Promise\.allSettled\(earlyDrains\.map/, '调度与宿主能力 drain 都 settle 后再继续');
  assert.match(server, /try \{ releaseLock\(\); \} catch/, '锁在 teardown 末尾释放');
  assert.match(server, /server\.close = \(callback\) =>/, '公开 HTTP close 入口复用 teardown');
  const migration = read('scripts/migrate-memory.js');
  assert.match(migration, /purpose: 'migration'/);
  assert.match(migration, /finally \{ lock\.releaseSync\(\); \}/);
  assert.match(migration, /dataLock\.inspect\(args\.dataDir\)/, '预览读前/读后查锁');
  const lock = read('src/memory/dataLock.js');
  assert.match(lock, /linkSync/, '锁文件必须原子创建且首行即完整 owner');
  assert.match(lock, /data\.lock\.recover/, '陈旧锁恢复需要单恢复者守卫');
  assert.match(lock, /data_lock_unknown/, '无法判定的锁必须 fail-closed');
  assert.match(lock, /data_lock_recovering/, '活守卫要能区分正常恢复中');
  assert.match(lock, /data_lock_guard_stale/, '死守卫必须 fail-closed 给人工诊断');
  assert.match(lock, /data_lock_guard_unknown/, '坏守卫必须 fail-closed');
  assert.doesNotMatch(lock, /setInterval|readHeartbeat|heartbeatAt/, '不能用心跳时间做恢复判断');
  assert.match(server, /isDataLockError/, 'server CLI 必须接住所有 data_lock_* 错误码');
});


test('provider invoke closes admission and closeAndDrain waits for admitted handlers', async () => {
  const { UnifiedCapabilityDispatcher } = require('../src/services/unifiedCapabilityDispatcher');
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: {} });
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  dispatcher.invokeAdmitted = async () => gate;
  const invocation = dispatcher.invoke('test', {});
  assert.equal(dispatcher.providerActive, 1);
  let drained = false;
  const closing = dispatcher.closeAndDrain().then(() => { drained = true; });
  await assert.rejects(dispatcher.invoke('test', {}), { code: 'capability_shutdown' });
  await Promise.resolve();
  assert.equal(drained, false);
  release('done');
  assert.equal(await invocation, 'done');
  await closing;
  assert.equal(drained, true);
  assert.equal(dispatcher.providerActive, 0);
});
