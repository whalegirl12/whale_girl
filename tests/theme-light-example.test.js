'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {validate, zip} = require('../scripts/theme-dev');

async function main() {
  const root = path.join(__dirname, '../launcher_flutter/examples/html-light-theme');
  const bundle = validate(root);
  assert.equal(bundle.files.size, 5);
  assert.ok(zip(bundle.files).length > 0);
  const ids = ['running', 'ready', 'bridge', 'wechat', 'busy', 'uptime', 'notice', 'version',
    'appearance-state', 'toggle-appearance', 'persona-list', 'select-persona',
    'display-name', 'save-display-name', 'start-runtime', 'stop-runtime',
    'minimize-window', 'maximize-window', 'restore-window'];
  const nodes = new Map();
  for (const id of ids) {
    nodes.set(`#${id}`, {textContent: '', value: '', dataset: {}, disabled: false,
      classList: {add() {}, remove() {}, toggle() {}},
      addEventListener(event, callback) {this[event] = callback;},
      replaceChildren(...items) {this.children = items; this.value = items[0]?.value || '';},
      add(item) {this.children = [...(this.children || []), item]; this.value = item.value || '';}});
  }
  const pages = ['status', 'persona', 'reminders', 'bridge', 'settings', 'stickers', 'voice', 'moments', 'diagnostics', 'plugins', 'themes'];
  const buttons = pages.map(page => ({dataset: {page}, addEventListener(event, callback) {
    assert.equal(event, 'click'); this.click = callback;
  }}));
  const eventListeners = new Map();
  let runtimeListener;
  let readyCalls = 0;
  let subscriptions = 0;
  const navigations = [];
  const runtimeCalls = [];
  const personaCalls = [];
  const saved = new Map();
  saved.set('compactStatus', true);
  saved.set('rowDensity', 1.2);
  let compactStatus = false;
  const cssVariables = new Map();
  let settings = {theme: 'light'};
  const windowCalls = [];
  const context = vm.createContext({Option: function(text, value) {this.text = text; this.value = value;},
    document: {querySelector: key => nodes.get(key), querySelectorAll: () => buttons,
      body: {classList: {toggle(name, enabled) {if (name === 'compact-status') compactStatus = enabled;}}},
      documentElement: {style: {setProperty(name, value) {cssVariables.set(name, value);}}},
      createElement: () => ({})}, whale: {
    ready: async () => ({version: '4.9.0', sdkVersion: '1.0.0'}),
    runtime: {getStatus: async () => ({running: false, uptimeSeconds: 5}),
      start: async () => runtimeCalls.push('start'), stop: async () => runtimeCalls.push('stop')},
    storage: {get: async key => saved.get(key) ?? null, set: async (key, value) => saved.set(key, value)},
    settings: {get: async () => ({...settings}), update: async patch => (settings = {...settings, ...patch})},
    persona: {list: async () => [{id: 'p1', name: '测试预设'}], select: async id => personaCalls.push(id)},
    window: {minimize: async () => windowCalls.push('minimize'),
      maximize: async () => windowCalls.push('maximize'), restore: async () => windowCalls.push('restore')},
    events: {on: (event, callback) => {eventListeners.set(event, callback); subscriptions++; if (event === 'runtime.changed') runtimeListener = callback;}},
    theme: {ready: async () => {
      assert.match(nodes.get('#version').textContent, /4.9.0/);
      assert.equal(nodes.get('#running').textContent, '未启动');
      assert.equal(subscriptions, 2);
      readyCalls++;
    }},
    navigation: {openNative: async page => navigations.push(page)},
  }});
  vm.runInContext(fs.readFileSync(path.join(root, bundle.theme.ui.script), 'utf8'), context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(readyCalls, 1);
  assert.equal(nodes.get('#persona-list').children[0].value, 'p1');
  assert.equal(compactStatus, true);
  assert.equal(cssVariables.get('--row-density'), '1.2');
  runtimeListener({running: true, ready: true, uptimeSeconds: 32});
  assert.equal(nodes.get('#running').textContent, '运行中');
  assert.equal(nodes.get('#uptime').textContent, '32 秒');
  for (const button of buttons) {await button.click(); assert.equal(button.disabled, false);}
  assert.deepEqual(navigations, pages);
  await nodes.get('#start-runtime').click({currentTarget: nodes.get('#start-runtime')});
  await nodes.get('#stop-runtime').click({currentTarget: nodes.get('#stop-runtime')});
  await nodes.get('#minimize-window').click({currentTarget: nodes.get('#minimize-window')});
  await nodes.get('#maximize-window').click({currentTarget: nodes.get('#maximize-window')});
  await nodes.get('#restore-window').click({currentTarget: nodes.get('#restore-window')});
  await nodes.get('#toggle-appearance').click({currentTarget: nodes.get('#toggle-appearance')});
  assert.equal(navigations.at(-1), 'themes');
  await nodes.get('#select-persona').click({currentTarget: nodes.get('#select-persona')});
  nodes.get('#display-name').value = '本机偏好';
  await nodes.get('#save-display-name').click({currentTarget: nodes.get('#save-display-name')});
  assert.deepEqual(runtimeCalls, ['start', 'stop']);
  assert.deepEqual(windowCalls, ['minimize', 'maximize', 'restore']);
  assert.deepEqual(personaCalls, ['p1']);
  assert.equal(settings.theme, 'light');
  assert.equal(saved.get('displayName'), '本机偏好');
  saved.set('compactStatus', false);
  saved.set('rowDensity', 0.8);
  eventListeners.get('storage.changed')({operation: 'set', keys: ['compactStatus', 'rowDensity'], revision: 1});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(compactStatus, false);
  assert.equal(cssVariables.get('--row-density'), '0.8');
  saved.delete('compactStatus');
  saved.delete('rowDensity');
  eventListeners.get('storage.changed')({operation: 'clear', revision: 2});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(compactStatus, false);
  assert.equal(cssVariables.get('--row-density'), '1');
  assert.equal(nodes.get('#display-name').value, '本机偏好', 'preference refresh preserves edited text');
  console.log('Light HTML theme tests passed');
}
main().catch(error => {console.error(error); process.exitCode = 1;});
