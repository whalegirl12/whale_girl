'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

async function main() {
  for (const name of ['html-full-theme', 'html-light-theme']) {
    const root = path.join(__dirname, '../launcher_flutter/examples', name);
    const source = fs.readFileSync(path.join(root, 'ui/app.js'), 'utf8');
    const html = fs.readFileSync(path.join(root, 'ui/index.html'), 'utf8');
    const nodes = new Map();
    const makeNode = () => ({textContent: '', disabled: false, children: [],
      replaceChildren(...items) {this.children = items;},
      addEventListener(event, callback) {this[event] = callback;}});
    for (const id of ['business-tools', 'sticker-summary', 'sticker-items', 'diagnostic-summary',
      'installed-plugins', 'plugin-summary', 'business-notice', 'refresh-business', 'rescan-stickers']) {
      assert.ok(html.includes(`id="${id}"`), `${name}: ${id}`);
      nodes.set('#' + id, makeNode());
    }
    let rescanWrites = 0, denied = false, pluginFailure = false, canRescan = true;
    const context = vm.createContext({document: {querySelector: id => nodes.get(id), createElement: makeNode},
      whale: {
        capabilities: {get: async () => ({stickersWrite: canRescan})},
        stickers: {
          getStatus: async () => ({enabled: true, total: 1, categories: [{id: 'happy'}]}),
          list: async ({limit}) => {assert.equal(limit, 20); return [{label: '<b>分类</b>', tags: ['问候']}];},
          rescan: async () => {if (denied) throw {code: 'PERMISSION_DENIED'}; rescanWrites++;},
        },
        diagnostics: {summary: async () => ({ready: true, hasError: false,
          counters: {received: 8, replied: 7, failed: 1}})},
        plugins: {list: async ({limit}) => {
          assert.equal(limit, 20);
          if (pluginFailure) throw {code: 'PLUGINS_OPERATION_FAILED'};
          return [{name: '<script>title</script>', version: '1.0.0', kind: 'plugin', enabled: true}];
        }},
      }});
    vm.runInContext(source.slice(source.indexOf('function setupThemeBusiness()'),
      source.indexOf('const refreshThemeBusiness')) + '\nglobalThis.refresh = setupThemeBusiness();', context);
    await context.refresh();
    assert.match(nodes.get('#sticker-summary').textContent, /1 个表情/);
    assert.match(nodes.get('#sticker-items').children[0].textContent, /<b>分类<\/b>/);
    assert.match(nodes.get('#installed-plugins').children[0].textContent, /<script>title<\/script>/);
    assert.match(nodes.get('#diagnostic-summary').textContent, /接收 8 · 回复 7 · 失败 1/);
    const rescan = nodes.get('#rescan-stickers');
    denied = true;
    await rescan.click({currentTarget: rescan});
    assert.equal(rescanWrites, 0);
    assert.match(nodes.get('#business-notice').textContent, /PERMISSION_DENIED/);
    assert.equal(rescan.disabled, false);
    denied = false;
    await rescan.click({currentTarget: rescan});
    assert.equal(rescanWrites, 1);
    assert.equal(nodes.get('#business-notice').textContent, '表情包已重新扫描。');
    pluginFailure = true;
    canRescan = false;
    const button = nodes.get('#refresh-business');
    const event = {currentTarget: button};
    const pending = button.click(event);
    event.currentTarget = null;
    await pending;
    assert.equal(button.disabled, false);
    assert.equal(rescan.disabled, true);
    assert.match(nodes.get('#plugin-summary').textContent, /PLUGINS_OPERATION_FAILED/);
    assert.match(nodes.get('#diagnostic-summary').textContent, /服务就绪/,
      'one unavailable business must not discard other summaries');
  }
  console.log('HTML theme business example tests passed');
}
main().catch(error => {console.error(error); process.exitCode = 1;});
