'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const plain = value => JSON.parse(JSON.stringify(value));

async function main() {
  const events = [];
  const window = {dispatchEvent: event => events.push(event)};
  vm.runInNewContext(fs.readFileSync(path.join(__dirname,
    '../launcher_flutter/examples/theme-dev/mock-sdk.js'), 'utf8'), {
    window, CustomEvent: function(type, options) { this.type = type; this.detail = options.detail; },
  });
  const {stickers, diagnostics, plugins, capabilities} = window.whale;
  const caps = await capabilities.get();
  for (const field of ['stickersRead', 'stickersWrite', 'diagnosticsRead', 'pluginsRead']) {
    assert.equal(caps[field], true);
  }
  const status = await stickers.getStatus();
  assert.deepEqual(plain(status), {enabled: true, total: 1,
    categories: [{id: 'happy', label: '开心', count: 1}]});
  status.categories[0].label = 'consumer mutation';
  assert.equal((await stickers.getStatus()).categories[0].label, '开心');
  const items = await stickers.list({limit: 1, category: 'happy'});
  assert.deepEqual(plain(items), [{id: 'preview-happy', category: 'happy', label: '开心', tags: ['开心', '问候']}]);
  items[0].label = 'consumer mutation'; items[0].tags.push('consumer mutation');
  assert.equal((await stickers.list())[0].label, '开心');
  assert.deepEqual(plain((await stickers.list())[0].tags), ['开心', '问候']);
  assert.equal((await stickers.list({category: 'missing'})).length, 0);

  const installed = await plugins.list({limit: 1});
  assert.deepEqual(plain(installed), [{id: 'preview-theme', name: '预览主题', version: '1.0.0', kind: 'theme', enabled: false}]);
  installed[0].name = 'consumer mutation';
  assert.equal((await plugins.list())[0].name, '预览主题');
  for (const list of [stickers.list, plugins.list]) {
    for (const options of [{limit: null}, {limit: 0}, {limit: 101}, {limit: 1.5},
      {limit: '1'}, {limit: Infinity}, {unknown: true}, []]) {
      await assert.rejects(list(options), {code: 'INVALID_PARAMS'});
    }
  }
  for (const category of ['', '../escape', '/absolute', 'C:\\absolute', 'x/invalid', {}, null]) {
    await assert.rejects(stickers.list({category}), {code: 'INVALID_PARAMS'});
  }
  const summary = await diagnostics.summary();
  assert.deepEqual(Object.keys(summary).sort(), ['running', 'ready', 'bridgeConnected',
    'wechatConnected', 'uptimeSeconds', 'hasError', 'counters', 'bridge'].sort());
  assert.deepEqual(plain(summary.counters), {received: 0, replied: 0, sent: 0, failed: 0});
  summary.counters.received = 99; summary.bridge.uiaReady = true;
  assert.equal((await diagnostics.summary()).counters.received, 0);
  assert.equal((await diagnostics.summary()).bridge.uiaReady, false);
  window.whalePreview.setRuntime({running: true, ready: true});
  assert.equal((await diagnostics.summary()).running, true);
  assert.equal((await diagnostics.summary()).ready, true);
  assert.equal(events.length, 0, 'read operations and rejected parameters must not emit business writes');
  assert.equal(await stickers.rescan(), null);
  assert.deepEqual(plain(events), [{type: 'whale-preview:operation', detail: {method: 'stickers.rescan'}}]);
  console.log('Theme business preview tests passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
