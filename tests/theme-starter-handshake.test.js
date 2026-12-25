'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const os = require('node:os');
const {previewServer} = require('../scripts/theme-dev');

async function exercise(name) {
  const calls = [];
  const nodes = new Map();
  const document = {querySelector(selector) {
    if (!nodes.has(selector)) nodes.set(selector, {
      textContent: '', handlers: {},
      addEventListener(type, handler) { this.handlers[type] = handler; },
    });
    return nodes.get(selector);
  }};
  const whale = {
    ready: async () => { calls.push('ready'); return {version: '4.9.0'}; },
    theme: {ready: async () => { calls.push('activated'); }},
    runtime: {getStatus: async () => { calls.push('status'); return {running: true}; }},
    navigation: {openNative: async page => { calls.push(page); }},
  };
  const root = path.join(__dirname, '../launcher_flutter/examples', name);
  const source = fs.readFileSync(path.join(root, 'ui/app.js'), 'utf8');
  vm.runInNewContext(source, {document, whale});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls[0], 'ready');
  assert.ok(calls.includes('activated'), `${name} must signal the host to activate`);
  {
    await nodes.get('#refresh').handlers.click();
    assert.match(nodes.get(name === 'html-minimal-theme' ? '.status' : '.card p').textContent, /运行中/);
    await nodes.get('#open-native').handlers.click();
    assert.ok(calls.includes('settings'));
  }
  for (const file of fs.readdirSync(path.join(root, 'ui')).filter(file => file.endsWith('.html'))) {
    assert.doesNotMatch(fs.readFileSync(path.join(root, 'ui', file), 'utf8'), /<script[^>]+src=["'](?:\.\/)?app\.js/i,
      'host must inject the manifest script exactly once');
  }
}

(async () => {
  await exercise('html-minimal-theme');
  await exercise('html-partial-theme');
  const server = previewServer(path.join(__dirname, '../launcher_flutter/examples/html-partial-theme'));
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    for (const page of ['status', 'settings']) {
      const response = await fetch(`http://127.0.0.1:${server.address().port}/ui/${page}.html`);
      assert.equal(response.status, 200);
      const html = await response.text();
      assert.match(html, /__whale\/mock.js/);
      assert.equal((html.match(/src="\/ui\/app.js"/g) || []).length, 1);
      assert.match(html, /previewVersion/);
    }
  } finally { await new Promise(resolve => server.close(resolve)); }
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-color-preview-'));
  fs.cpSync(path.join(__dirname, '../launcher_flutter/examples/color-theme'), directory, {recursive: true});
  const file = path.join(directory, 'theme.json');
  const theme = JSON.parse(fs.readFileSync(file, 'utf8'));
  theme.colors.background = '</style><script>alert(1)</script>';
  fs.writeFileSync(file, JSON.stringify(theme));
  const colorServer = previewServer(directory);
  await new Promise(resolve => colorServer.listen(0, '127.0.0.1', resolve));
  try {
    const html = await (await fetch(`http://127.0.0.1:${colorServer.address().port}/`)).text();
    assert.doesNotMatch(html, /<script>alert/);
    assert.match(html, /&lt;script&gt;/);
  } finally {
    await new Promise(resolve => colorServer.close(resolve));
    fs.rmSync(directory, {recursive: true, force: true});
  }
  console.log('Starter SDK handshake, status and native fallback passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
