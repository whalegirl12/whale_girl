'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname,
  '../launcher_flutter/lib/data/theme/theme_sdk.dart'), 'utf8').split("r'''")[1].split("''';")[0];

async function main() {
  let onReady;
  let timeout;
  const requests = [];
  const responseFor = request => ({id: request.id, ok: true,
    result: {running: true}});
  const events = new Map();
  const window = {addEventListener: (name, listener) => {
    events.set(name, listener);
    if (name === 'flutterInAppWebViewPlatformReady') onReady = listener;
  }};
  const context = vm.createContext({window,
    setTimeout: callback => { timeout = callback; return 1; }, clearTimeout() {}});
  vm.runInContext(source, context);
  const pending = window.whale.runtime.getStatus();
  assert.equal(requests.length, 0);
  window.flutter_inappwebview = {callHandler: async (handler, request) => {
    requests.push({handler, request});
    return responseFor(request);
  }};
  onReady();
  assert.equal((await pending).running, true);
  assert.equal(requests[0].handler, 'whaleTheme');
  assert.equal(requests[0].request.method, 'runtime.getStatus');
  assert.match(requests[0].request.id, /^[a-z0-9-]+$/);
  await window.whale.navigation.openNative('settings');
  assert.equal(requests[1].request.params.page, 'settings');
  await window.whale.navigation.getCurrent();
  await window.whale.navigation.navigate('themes');
  assert.equal(requests[2].request.method, 'navigation.getCurrent');
  assert.equal(requests[3].request.method, 'navigation.navigate');
  assert.equal(requests[3].request.params.page, 'themes');
  window.flutter_inappwebview.callHandler = async (_, request) => ({
    id: request.id, ok: false, error: {code: 'THEME_INACTIVE'}});
  await assert.rejects(window.whale.app.getInfo(), {code: 'THEME_INACTIVE'});
  assert.equal(Object.isFrozen(window.whale), true);
  let changes = 0;
  const unsubscribe = window.whale.events.on('runtime.changed', status => {
    assert.equal(status.running, true);
    assert.equal(Object.isFrozen(status), true);
    changes++;
  });
  window.whale.events.on('runtime.changed', () => { throw new Error('theme bug'); });
  let secondChanges = 0;
  const second = () => { secondChanges++; };
  window.whale.events.on('runtime.changed', second);
  events.get('whale:runtime.changed')({detail: {running: true}});
  assert.equal(changes, 1);
  assert.equal(secondChanges, 1);
  unsubscribe();
  window.whale.events.off('runtime.changed', second);
  events.get('whale:runtime.changed')({detail: {running: true}});
  assert.equal(changes, 1);
  assert.equal(secondChanges, 1);
  const changedSettings = [];
  const changedStorage = [];
  const changedNavigation = [];
  const stopNavigation = window.whale.events.on('navigation.changed', value => {
    assert.equal(Object.isFrozen(value), true);
    changedNavigation.push(value);
  });
  events.get('whale:navigation.changed')({detail: {page: 'themes'}});
  stopNavigation();
  events.get('whale:navigation.changed')({detail: {page: 'status'}});
  assert.deepEqual(JSON.parse(JSON.stringify(changedNavigation)), [{page: 'themes'}]);
  const stopSettings = window.whale.events.on('settings.changed', value => {
    assert.equal(Object.isFrozen(value), true);
    changedSettings.push(value);
  });
  const storageListener = value => {
    assert.equal(Object.isFrozen(value), true);
    changedStorage.push(value);
  };
  const stopStorage = window.whale.events.on('storage.changed', storageListener);
  events.get('whale:settings.changed')({detail: {theme: 'light'}});
  events.get('whale:storage.changed')({detail: {revision: 1, operation: 'set', key: 'density'}});
  stopSettings();
  window.whale.events.off('storage.changed', storageListener);
  events.get('whale:settings.changed')({detail: {theme: 'dark'}});
  events.get('whale:storage.changed')({detail: {revision: 2, operation: 'clear'}});
  assert.deepEqual(JSON.parse(JSON.stringify(changedSettings)), [{theme: 'light'}]);
  assert.deepEqual(JSON.parse(JSON.stringify(changedStorage)),
    [{revision: 1, operation: 'set', key: 'density'}]);

  const delayedWindow = {addEventListener: (name, callback) => {
    if (name === 'flutterInAppWebViewPlatformReady') onReady = callback;
  }};
  vm.runInContext(source, vm.createContext({window: delayedWindow,
    setTimeout: callback => { timeout = callback; return 1; }, clearTimeout() {}}));
  const timedOut = delayedWindow.whale.ready();
  timeout();
  await assert.rejects(timedOut, {code: 'THEME_TIMEOUT'});
  let lateCalls = 0;
  delayedWindow.flutter_inappwebview = {callHandler: () => { lateCalls++; }};
  onReady();
  await Promise.resolve();
  assert.equal(lateCalls, 0);
  const calls = [];
  window.flutter_inappwebview.callHandler = async (_, request) => {
    calls.push(JSON.parse(JSON.stringify(request)));
    return responseFor(request);
  };
  await window.whale.theme.ready();
  await window.whale.runtime.start();
  await window.whale.runtime.stop();
  await window.whale.runtime.restart();
  await window.whale.storage.set('density', 'compact');
  await window.whale.storage.get('density');
  await window.whale.storage.remove('density');
  await window.whale.storage.clear();
  assert.deepEqual(calls.map(item => item.method), ['theme.ready', 'runtime.start',
    'runtime.stop', 'runtime.restart', 'storage.set', 'storage.get', 'storage.remove', 'storage.clear']);
  assert.deepEqual(calls[4].params, {key: 'density', value: 'compact'});
  await window.whale.settings.get();
  await window.whale.settings.update({theme: 'light'});
  await window.whale.persona.list();
  await window.whale.persona.select('default');
  await window.whale.reminders.list({limit: 20});
  await window.whale.reminders.create({chatId: 'peer', text: '开会', dueAt: 123456, chatType: 'group'});
  await window.whale.reminders.cancel('reminder-1');
  await window.whale.window.minimize();
  await window.whale.window.maximize();
  await window.whale.window.restore();
  assert.deepEqual(calls.slice(8).map(item => item.method), ['settings.get',
    'settings.update', 'persona.list', 'persona.select', 'reminders.list',
    'reminders.create', 'reminders.cancel', 'window.minimize',
    'window.maximize', 'window.restore']);
  assert.deepEqual(calls[9].params, {patch: {theme: 'light'}});
  assert.deepEqual(calls[11].params, {id: 'default'});
  assert.deepEqual(calls[12].params, {limit: 20});
  assert.deepEqual(calls[13].params, {chatId: 'peer', text: '开会', dueAt: 123456, chatType: 'group'});
  assert.deepEqual(calls[14].params, {id: 'reminder-1'});
  const businessStart = calls.length;
  await window.whale.stickers.getStatus();
  await window.whale.stickers.list({category: 'happy', limit: 10});
  await window.whale.stickers.rescan();
  await window.whale.diagnostics.summary();
  await window.whale.plugins.list({limit: 5});
  assert.deepEqual(calls.slice(businessStart).map(item => item.method),
    ['stickers.getStatus', 'stickers.list', 'stickers.rescan', 'diagnostics.summary', 'plugins.list']);
  assert.deepEqual(calls[businessStart + 1].params, {category: 'happy', limit: 10});
  assert.deepEqual(calls[businessStart + 4].params, {limit: 5});
  const expandedStart = calls.length;
  await window.whale.voice.providers();
  await window.whale.voice.models('volcengine');
  await window.whale.voice.voices('volcengine', 'preview-model');
  await window.whale.voice.getSettings();
  await window.whale.voice.update({enabled: true});
  await window.whale.moments.getSettings();
  await window.whale.moments.list({limit: 5});
  await window.whale.moments.update({enabled: false});
  await window.whale.persona.get();
  await window.whale.persona.update({name: '示例'}, 'first');
  await window.whale.persona.presets.list();
  await window.whale.persona.presets.create('副本', 'first');
  await window.whale.persona.presets.rename('copy', '改名');
  await window.whale.persona.presets.delete('copy');
  await window.whale.bridge.getStatus();
  await window.whale.bridge.restart();
  await window.whale.reminders.getSettings();
  await window.whale.reminders.updateSettings({enabled: false});
  assert.deepEqual(calls.slice(expandedStart).map(item => item.method), [
    'voice.providers','voice.models','voice.voices','voice.getSettings','voice.update',
    'moments.getSettings','moments.list','moments.update','persona.get','persona.update',
    'persona.presets.list','persona.presets.create','persona.presets.rename','persona.presets.delete',
    'bridge.getStatus','bridge.restart','reminders.getSettings','reminders.updateSettings']);
  assert.deepEqual(calls[expandedStart + 9].params, {patch: {name: '示例'}, expectedSourcePreset: 'first'});
  await Promise.all([
    window.whale.storage.get('density'),
    window.whale.settings.get(),
    window.whale.runtime.getStatus()
  ]);
  assert.equal(new Set(calls.map(item => item.id)).size, calls.length,
    'concurrent and sequential SDK operations must have unique request IDs');
  console.log('Theme SDK tests passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
