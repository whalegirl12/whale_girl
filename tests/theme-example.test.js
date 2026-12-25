'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
async function main() {
  const root = path.join(__dirname, '../launcher_flutter/examples/html-full-theme');
  const theme = JSON.parse(fs.readFileSync(path.join(root, 'theme.json'), 'utf8'));
  const html = fs.readFileSync(path.join(root, theme.ui.entry), 'utf8');
  const listeners = new Map(), nodes = new Map(), writes = [], navigations = [];
  for (const selector of ['#runtime-label', '#app-version', '.pill', '#open-settings', '#connection-state', '#persona-list', '#select-persona', '#appearance-state', '#notice', '#start-runtime', '#stop-runtime', '#disable-motion']) {
    const classes = new Set();
    nodes.set(selector, {textContent: '', value: 'default', dataset: {}, disabled: false,
      children: [], replaceChildren(...children) { this.children = children; },
      classList: {toggle() {}, add: name => classes.add(name), remove: name => classes.delete(name), contains: name => classes.has(name)},
      addEventListener(event, callback) {
        const key = `${selector}:${event}`;
        listeners.set(key, [...(listeners.get(key) || []), callback]);
      }});
  }
  const eventListeners = new Map();
  const pages = ['voice', 'moments', 'settings', 'plugins', 'themes'];
  const themePages = ['status', 'persona', 'reminders', 'bridge', 'settings', 'stickers', 'diagnostics', 'plugins', 'voice', 'moments'];
  const themeNavigations = [];
  const themeButtons = themePages.map(page => ({dataset: {themePage: page}, attributes: {}, setAttribute(key, value) {this.attributes[key] = value;}, removeAttribute(key) {delete this.attributes[key];}, addEventListener(event, callback) {this[event] = callback;}}));
  const panels = ['status', 'status bridge', 'status persona', 'status settings', 'reminders'].map(themeSection => ({dataset: {themeSection}}));
  const nativeButtons = pages.map(page => ({dataset: {page}, addEventListener(event, callback) {this[event] = callback;}}));
  let readyCalls = 0, subscriptions = 0, runtimeListener, rejectStorage = false, storageValue = false, runtimeCalls = [];
  const context = vm.createContext({document: {body: {classList: {toggle() {}}}, querySelector: selector => nodes.get(selector), querySelectorAll: selector => selector === '[data-page]' ? nativeButtons : selector === '[data-theme-page]' ? themeButtons : panels, createElement: () => ({})}, whale: {
    theme: {ready: async () => null},
    ready: async () => { readyCalls++; return {version: '4.9.0', sdkVersion: '1.0.0'}; },
    runtime: {getStatus: async () => ({running: false, ready: false}), start: async () => runtimeCalls.push('start'), stop: async () => runtimeCalls.push('stop')},
    persona: {list: async () => [{id: 'default', name: '<b>安全文本</b>'}], select: async id => { writes.push(['persona', id]); }},
    storage: {get: async key => key === 'disableMotion' ? storageValue : null, set: async (key, value) => { if (rejectStorage) throw {code: 'DENIED'}; storageValue = value; return null; }},
    events: {on(event, listener) { eventListeners.set(event, listener); subscriptions++; if (event === 'runtime.changed') runtimeListener = listener; }},
    navigation: {openNative: async page => navigations.push(page), getCurrent: async () => ({page: 'status'}), navigate: async page => {themeNavigations.push(page); eventListeners.get('navigation.changed')({page});}},
  }});
  for (const match of html.matchAll(/<script\b[^>]*src=["']([^"']+)["'][^>]*>/gi)) {
    vm.runInContext(fs.readFileSync(path.join(root, path.dirname(theme.ui.entry), match[1]), 'utf8'), context);
  }
  if (theme.ui.script) vm.runInContext(fs.readFileSync(path.join(root, theme.ui.script), 'utf8'), context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(readyCalls, 1);
  assert.equal(subscriptions, 3);
  assert.match(nodes.get('#app-version').textContent, /4\.9\.0/);
  assert.equal(nodes.get('#runtime-label').textContent, '鲸鲸内核未启动');
  runtimeListener({running: true, ready: true, bridgeConnected: true, wechatConnected: true});
  assert.equal(nodes.get('#runtime-label').textContent, '鲸鲸内核运行中');
  assert.match(nodes.get('#connection-state').textContent, /微信桥接：已连接/);
  async function click(selector) {
    const callbacks = listeners.get(`${selector}:click`);
    assert.equal(callbacks.length, 1);
    await callbacks[0]({currentTarget: nodes.get(selector)});
  }
  await click('#start-runtime');
  await click('#stop-runtime');
  assert.deepEqual(runtimeCalls, ['start', 'stop']);
  const motion = nodes.get('#disable-motion');
  assert.equal(motion.checked, false);
  motion.checked = true;
  const motionChange = listeners.get('#disable-motion:change')[0];
  await motionChange({currentTarget: null});
  assert.equal(storageValue, true);
  eventListeners.get('storage.changed')({key: 'disableMotion'});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(motion.checked, true);
  storageValue = false;
  eventListeners.get('storage.changed')({keys: ['disableMotion']});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(motion.checked, false);
  motion.checked = true;
  rejectStorage = true;
  await motionChange({currentTarget: null});
  assert.equal(motion.checked, false);
  rejectStorage = false;
  motion.checked = true;
  eventListeners.get('storage.changed')({operation: 'clear'});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(motion.checked, false);
  await click('#open-settings');
  assert.deepEqual(navigations, ['settings']);
  for (const button of nativeButtons) await button.click();
  assert.deepEqual(navigations, ['settings', ...pages]);
  for (const page of pages) assert.ok(html.includes(`data-page="${page}"`));
  for (const page of themePages) assert.ok(html.includes(`data-theme-page="${page}"`));
  await themeButtons[2].click();
  assert.deepEqual(themeNavigations, ['reminders']);
  assert.equal(panels[0].hidden, true);
  assert.equal(panels[4].hidden, false);
  assert.equal(themeButtons[2].attributes['aria-current'], 'page');
  eventListeners.get('navigation.changed')({page: 'persona'});
  assert.equal(panels[2].hidden, false);
  assert.equal(panels[4].hidden, true);
  assert.equal(themeButtons[2].attributes['aria-current'], undefined);
  assert.equal(nodes.get('#persona-list').children[0].textContent, '<b>安全文本</b>');
  assert.equal(nodes.get('#select-persona').disabled, false);
  await click('#select-persona');
  assert.doesNotMatch(html, /id="toggle-appearance"/);
  assert.deepEqual(writes, [['persona', 'default']]);
  assert.equal(navigations.at(-1), 'themes');
  assert.ok(!html.includes('切换深浅色'));
  context.whale.persona.list = async () => { throw {code: 'local'}; };
  await context.loadPersonas();
  assert.equal(nodes.get('#select-persona').disabled, true);
  assert.match(nodes.get('#persona-list').children[0].textContent, /暂时无法读取/);
  assert.doesNotMatch(html, /data-theme-section="status (voice|stickers|reminders)/);
  console.log('Theme example tests passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });