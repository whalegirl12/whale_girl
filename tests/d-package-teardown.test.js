'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { EventEmitter } = require('node:events');
const { startServer } = require('../server');
const { createLogger } = require('../src/infra/logger');

async function boot(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-d3-teardown-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 4 }));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    server: { port: 0, host: '127.0.0.1' },
    features: { envContext: false, plugins: false, stickers: false },
    env: { autoDetect: false },
  }));
  const instance = await startServer({ root, env: { WHALE_LOG_FILE: '', WHALE_TEST_NO_SHELL: '1' }, port: 0 });
  t.after(async () => { try { await instance.close(); } catch { /* teardown result is asserted by each test */ } });
  return instance;
}

function barrier() {
  let release, enter;
  const promise = new Promise(resolve => { release = resolve; });
  const entered = new Promise(resolve => { enter = resolve; });
  return { promise, entered, release: () => release(), enter: () => enter() };
}

function gateMethod(target, method, gate, after = () => {}) {
  const original = target[method].bind(target);
  target[method] = async (...args) => {
    gate.enter();
    await gate.promise;
    return after(original, args);
  };
}

function containsErrorCode(error, code, seen = new Set()) {
  if (!error || seen.has(error)) return false;
  seen.add(error);
  if (error.code === code) return true;
  return (error.errors || []).some(item => containsErrorCode(item, code, seen)) ||
    containsErrorCode(error.cause, code, seen);
}

test('D3 teardown awaits Logger, Sticker, Moments, Location and Relay disposers and shares close', async t => {
  const instance = await boot(t);
  const { runtime } = instance;
  const names = ['logger', 'sticker', 'moments', 'location', 'relay'];
  const gates = Object.fromEntries(names.map(name => [name, barrier()]));
  const loggerFile = path.join(os.tmpdir(), `whale-d3-rotate-${process.pid}-${Date.now()}.log`);
  const streams = [];
  const createWriteStream = fs.createWriteStream;
  const statSync = fs.statSync;
  t.mock.method(fs, 'createWriteStream', (file, options) => {
    if (file !== loggerFile) return createWriteStream(file, options);
    const stream = new EventEmitter();
    stream.write = () => true;
    stream.ends = 0;
    stream.end = () => { stream.ends++; };
    streams.push(stream);
    return stream;
  });
  t.mock.method(fs, 'statSync', (file, ...args) => file === loggerFile
    ? { size: 10 * 1024 * 1024 + 1 }
    : statSync(file, ...args));
  const flushLogger = createLogger({ level: 'silent', file: loggerFile });
  flushLogger.info('force rotation');
  assert.equal(streams.length, 2, 'fixture must hold one rotated stream and one current stream');
  runtime.logger.close = () => flushLogger.close();
  const likeGate = barrier();
  runtime.config.moments.autoLikeMaxPerDay = 3;
  runtime.moments.judgeLikes = async () => { likeGate.enter(); await likeGate.promise; return []; };
  const autoLike = runtime.moments.autoLike({ items: [{ id: 'like-fixture', nickname: 'peer', text: '今天真是美好的一天' }] });
  await likeGate.entered;
  const loggerClose = runtime.logger.close.bind(runtime.logger);
  gateMethod(runtime.logger, 'close', gates.logger, original => original());
  const stickerStop = runtime.stickerService.stop.bind(runtime.stickerService);
  gateMethod(runtime.stickerService, 'stop', gates.sticker, original => original());
  const momentsClose = runtime.moments.close.bind(runtime.moments);
  gateMethod(runtime.moments, 'close', gates.moments, original => original());
  const locationStop = runtime.stopLocationProbe;
  runtime.stopLocationProbe = async () => { gates.location.enter(); await gates.location.promise; return locationStop(); };
  const relayStop = runtime.relayManager.stopAll.bind(runtime.relayManager);
  gateMethod(runtime.relayManager, 'stopAll', gates.relay, original => original());

  const first = instance.close();
  const second = instance.close();
  assert.strictEqual(first, second);
  const callback = new Promise((resolve, reject) => instance.server.close(error => error ? reject(error) : resolve()));
  let teardownSettled = false;
  first.then(() => { teardownSettled = true; });
  for (const name of ['relay', 'moments', 'sticker', 'location', 'logger']) {
    await gates[name].entered;
    let settled = false;
    first.then(() => { settled = true; });
    await Promise.resolve();
    assert.equal(settled, false, `${name} disposer must hold teardown open`);
    gates[name].release();
    if (name === 'logger') {
      await Promise.resolve();
      await Promise.resolve();
      assert.deepEqual(streams.map(stream => stream.ends), [1, 1]);
      streams[0].emit('finish');
      streams[0].emit('close');
      await Promise.resolve();
      assert.equal(teardownSettled, false, 'rotated stream must remain part of server teardown');
      streams[1].emit('finish');
      streams[1].emit('close');
    }
    if (name === 'moments') {
      await Promise.resolve();
      await Promise.resolve();
      assert.equal(teardownSettled, false, 'Moments autoLike must hold server teardown open');
      likeGate.release();
      await autoLike;
    }
  }
  await Promise.all([first, callback]);
  assert.equal(typeof loggerClose, 'function');
  assert.equal(typeof stickerStop, 'function');
  assert.equal(typeof momentsClose, 'function');
  assert.equal(typeof relayStop, 'function');
});

test('D3 teardown continues after one resource rejects and reports the failure', async t => {
  const instance = await boot(t);
  const { runtime } = instance;
  let locationStopped = false, loggerClosed = false;
  const originalLocationStop = runtime.stopLocationProbe;
  runtime.stopLocationProbe = async () => { locationStopped = true; return originalLocationStop(); };
  const originalLoggerClose = runtime.logger.close.bind(runtime.logger);
  runtime.logger.close = async () => { loggerClosed = true; return originalLoggerClose(); };
  runtime.stickerService.stop = async () => { throw Object.assign(new Error('fixture sticker stop'), { code: 'STICKER_TEST' }); };
  runtime.config.moments.autoLikeMaxPerDay = 3;
  runtime.moments.judgeLikes = async () => { throw Object.assign(new Error('fixture autoLike'), { code: 'MOMENTS_TEST' }); };
  await runtime.moments.autoLike({ items: [{ id: 'like-error-fixture', nickname: 'peer', text: '今天真是美好的一天' }] });
  await assert.rejects(instance.close(), error => {
    return containsErrorCode(error, 'STICKER_TEST') && containsErrorCode(error, 'MOMENTS_TEST');
  });
  assert.equal(locationStopped, true);
  assert.equal(loggerClosed, true);
});

test('D3 teardown clears the Runtime MomentAutoComment delay before releasing its lock', async t => {
  const instance = await boot(t);
  const { runtime } = instance;
  runtime.config.moments.autoComment = true;
  let ran = 0;
  runtime.momentAutoComment.run = async () => { ran++; };
  runtime.momentAutoComment.onRead({ query: {}, items: [], images: {} });
  const timer = runtime.momentAutoComment.timer;
  assert.ok(timer, 'onRead should register its delayed timer');

  const clearTimeout = globalThis.clearTimeout.bind(globalThis);
  let timerCleared = false;
  t.mock.method(globalThis, 'clearTimeout', handle => {
    if (handle === timer) timerCleared = true;
    return clearTimeout(handle);
  });
  await instance.close();
  assert.equal(timerCleared, true);
  assert.equal(runtime.momentAutoComment.timer, null);
  assert.equal(ran, 0, 'closed Runtime must not run the delayed active comment');
});

test('D4 teardown waits for an already-started MomentAutoComment run', async t => {
  const instance = await boot(t);
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { runtime } = instance;
  runtime.config.moments.autoComment = true;
  let releaseRun, enterRun;
  const gate = new Promise(resolve => { releaseRun = resolve; });
  const entered = new Promise(resolve => { enterRun = resolve; });
  runtime.momentAutoComment.run = async () => { enterRun(); await gate; };
  runtime.momentAutoComment.onRead({ query: {}, items: [], images: {} });
  t.mock.timers.tick(20000);
  await entered;

  const closing = instance.close();
  for (let i = 0; !runtime.momentAutoComment._stopPromise && i < 20; i += 1) {
    await new Promise(resolve => setImmediate(resolve));
  }
  assert.ok(runtime.momentAutoComment._stopPromise, 'teardown must invoke the registered stop disposer');
  let settled = false;
  closing.then(() => { settled = true; });
  await Promise.resolve();
  assert.equal(settled, false, 'server teardown must remain blocked on the active comment run');
  releaseRun();
  await closing;
  assert.equal(runtime.momentAutoComment._running.size, 0);
});
