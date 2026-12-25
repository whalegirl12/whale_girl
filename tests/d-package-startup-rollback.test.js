'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { EventEmitter } = require('node:events');

const repo = path.resolve(__dirname, '..');

function loadServer(createRuntime, { failListen = false, events, lockState } = {}) {
  const source = fs.readFileSync(path.join(repo, 'server.js'), 'utf8');
  const fakeHttp = {
    createServer() {
      const server = new EventEmitter();
      server.listening = false;
      server.close = callback => { server.listening = false; callback?.(); return server; };
      server.listen = () => process.nextTick(() => {
        if (failListen) server.emit('error', Object.assign(new Error('fixture listen failure'), {
          code: 'EADDRINUSE', syscall: 'listen', port: 43123,
        }));
        else { server.listening = true; server.emit('listening'); }
      });
      return server;
    },
  };
  const runtimePaths = { dataDir: path.join(repo, 'data-fixture') };
  const stubs = {
    'node:http': fakeHttp,
    'node:events': require('node:events'),
    'node:fs': fs,
    'node:path': path,
    './src/infra/config': {
      ensureConfigFile() {}, loadConfig() {}, resolveRuntime() {}, maskKey() {}, projectRoot: () => repo,
    },
    './src/infra/platform': { resolveRuntimePaths: () => runtimePaths },
    './src/app': { createRuntime, VERSION: 'fixture' },
    './src/http/routes': { createRouter: () => ({ handle() {} }) },
    './src/http/util': { json() {} },
    './src/services/debug': { debugState() {}, debugSessions() {} },
    './src/services/status': { statusPayload() {}, replyChannelLabel: () => '' },
    './src/services/settings': { applySettings() {} },
    './src/services/prepareStop': { prepareStop: async () => true },
    './src/infra/probe': { now: () => 0, ms: () => 0, emit() {} },
    './src/infra/parentGuard': { watchParentPipe() {} },
    './src/infra/errors': { describeError: error => String(error?.message || error) },
    './src/memory/dataLock': { acquire() {
      events.push('lock-acquired');
      return { releaseSync() { events.push('lock-released'); lockState.released = true; return { status: 'deleted' }; } };
    } },
    './src/infra/localIpc': { takeSession: () => null },
  };
  const box = { exports: {} };
  vm.runInNewContext(source, {
    module: box,
    require(name) {
      if (Object.hasOwn(stubs, name)) return stubs[name];
      throw new Error(`unexpected server dependency: ${name}`);
    },
    process,
    console,
    setTimeout,
    clearTimeout,
  }, { filename: path.join(repo, 'server.js') });
  return box.exports;
}

function loadRuntimeWithPostRelayFailure({ relay, failure }) {
  const appFile = path.join(repo, 'src/app.js');
  const source = fs.readFileSync(appFile, 'utf8');
  const logger = {
    child() { return this; }, info() {}, warn() {}, error() {}, debug() {},
    close() { return Promise.resolve(); },
  };
  const config = {
    paths: { dataDir: path.join(repo, 'data-fixture'), storeFile: path.join(repo, 'data-fixture/store.json'),
      configFile: path.join(repo, 'config.json'), logFile: '' },
    log: { level: 'silent', trace: false }, memory: {}, server: {}, env: { autoDetect: false },
    features: { plugins: false, stickers: false, envContext: false }, watchConfig: false,
  };
  class Store {
    constructor() {}
    sweep() { return {}; }
    archiveCount() { return 0; }
    startupRecovery() { return Promise.resolve({}); }
    shutdown() { return Promise.resolve(); }
  }
  class Scheduler { every() {} stopAllAndDrain() { return Promise.resolve(); } }
  class Diary { start() {} stop() {} }
  class Bot {
    constructor() {
      this.plugins = { stop: () => Promise.resolve(), current: () => null };
      this.capabilities = {
        defineHost() {}, attachDurableStore() {}, closeAndDrain: () => Promise.resolve(),
        providers: () => [], hasProviders: () => false, invoke: () => Promise.resolve(),
      };
    }
  }
  class Moments { constructor() { this.dir = ''; } startAutoRead() {} close() { return Promise.resolve(); } }
  const stubs = {
    'node:path': path,
    './infra/config': { ensureConfigFile() {}, loadConfig: () => config },
    './infra/platform': { resolveRuntimePaths: () => ({ dataDir: config.paths.dataDir }) },
    './infra/logger': { createLogger: () => logger },
    './infra/ownerName': { migrateOwnerName() {} },
    './infra/configPatch': { watchConfigFile() {} },
    './infra/features': { isOn: () => false },
    './infra/configSchema': { validate: () => [] },
    './infra/errors': { describeError: error => String(error?.message || error) },
    './memory/store': { Store },
    './memory/backup': { writeSnapshot() {} },
    './memory/backupRestore': { recoverRestore() {} },
    './adapters/mediaCache': { cleanup() {} },
    './llm/client': { DeepSeekClient: class {} },
    './pipeline/bot': { Bot },
    './core/trace': { createTrace: () => ({ record() {} }) },
    './adapters/gateway': { createGateways() { throw failure; } },
    './persona/store': { apply() {}, load: () => ({}) },
    './services/stickerService': { StickerService: class { stop() {} } },
    './adapters/stickers': { setProbeLogger() {} },
    './infra/probe': { now: () => 0, ms: () => 0, emit() {}, startEventLoopProbe: () => null },
    './infra/scheduler': { Scheduler },
    './services/contacts': { ContactsCache: class {} },
    './services/momentComments': { MomentComments: class { tick() {} } },
    './services/features/moments': { accountReady: () => false },
    './services/moments': { MomentsService: Moments },
    './services/momentsPublisher': { MomentsPublisher: class {} },
    './services/momentAutoComment': { MomentAutoComment: class { stop() {} } },
    './services/reminderService': { ReminderService: class { sweepStale() { return {}; } } },
    './services/diary': { DiaryService: Diary },
    './services/digest': { DigestService: class {} },
    './services/location': { createLocationService: () => ({ startAutoProbe: () => () => Promise.resolve() }) },
    './services/pluginHost': { PluginHost: class {} },
    './services/pluginRelayManager': { PluginRelayManager: class { stopAll() { return relay.stopAll(); } } },
    './services/features': { createFeatureCapabilities: () => ({}) },
    './services/durableStore': { createDurableStore: () => ({}) },
    './services/streamingChat': { createStreamingChat: () => async () => ({}) },
    './services/pluginTaskAuthorization': { isPluginTaskAuthorized: () => false },
    './core/wechatSendPolicy': { sendDenial: () => null },
    '../package.json': { version: 'fixture' },
  };
  const box = { exports: {} };
  vm.runInNewContext(source, {
    module: box,
    require(name) {
      if (Object.hasOwn(stubs, name)) return stubs[name];
      throw new Error(`unexpected app dependency: ${name}`);
    },
    process,
    Date,
    setImmediate,
    clearImmediate,
    setTimeout,
    clearTimeout,
  }, { filename: appFile });
  return box.exports.createRuntime;
}

function gate() {
  let release, enter;
  const promise = new Promise(resolve => { release = resolve; });
  const entered = new Promise(resolve => { enter = resolve; });
  return { promise, release, entered, enter };
}

test('R21 createRuntime failure after Relay creation awaits Relay disposer before releasing lock', async () => {
  const events = [];
  const lockState = { released: false };
  const relayGate = gate();
  let relayStopped = false;
  const relayHandles = { interval: true, listener: true };
  const relay = {
    stopAll() {
      events.push('relay-stop');
      relayStopped = true;
      relayGate.enter();
      return relayGate.promise.then(() => {
        relayHandles.interval = false;
        relayHandles.listener = false;
        events.push('relay-settled');
      });
    },
  };
  const failure = new Error('post-relay assembly failure');
  const createRuntime = loadRuntimeWithPostRelayFailure({ relay, failure });
  const server = loadServer(createRuntime, { events, lockState });
  const starting = server.startServer({ root: repo, env: { WHALE_LOG_FILE: '' }, port: 0 });
  await relayGate.entered;
  assert.equal(relayStopped, true);
  assert.equal(lockState.released, false, 'lock must remain held until registered disposer settles');
  relayGate.release();
  await assert.rejects(starting, error => error === failure);
  assert.deepEqual(events.slice(-3), ['relay-stop', 'relay-settled', 'lock-released']);
  assert.deepEqual(relayHandles, { interval: false, listener: false }, 'Relay timer/listener fixture must be cleared before teardown resolves');
});

test('R22 listen failure awaits Relay and all registered disposers despite a rejection', async () => {
  const events = [];
  const lockState = { released: false };
  const relayGate = gate();
  const createRuntime = (_options) => {
    _options.onResource('first', () => { events.push('first'); });
    _options.onResource('failing', () => { events.push('failing'); throw new Error('fixture disposer failure'); });
    _options.onResource('relayManager', () => {
      events.push('relay-stop'); relayGate.enter();
      return relayGate.promise.then(() => events.push('relay-settled'));
    });
    _options.onResource('last', () => { events.push('last'); });
    return { config: { paths: { dataDir: path.join(repo, 'data-fixture') }, server: { host: '127.0.0.1', port: 0 } },
      logger: { warn() {}, error() {} } };
  };
  const server = loadServer(createRuntime, { failListen: true, events, lockState });
  const starting = server.startServer({ root: repo, env: { WHALE_LOG_FILE: '' }, port: 0 });
  await relayGate.entered;
  assert.equal(lockState.released, false, 'lock must stay held while Relay disposer is pending');
  relayGate.release();
  await assert.rejects(starting, error => {
    const hasResource = item => Boolean(item && (item.resource === 'failing'
      || (Array.isArray(item.errors) && item.errors.some(hasResource))
      || hasResource(item.cause)));
    return hasResource(error);
  });
  assert.ok(events.includes('first') && events.includes('failing') && events.includes('last'),
    'a rejecting disposer must not skip later registered disposers');
  assert.ok(events.indexOf('relay-settled') < events.indexOf('lock-released'));
  assert.equal(lockState.released, true);
  assert.equal(events.includes('CLOSE_BLOCKED'), false);
});
