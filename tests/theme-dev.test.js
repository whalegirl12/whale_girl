'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const {execFileSync} = require('node:child_process');
const {validate, zip, previewServer} = require('../scripts/theme-dev');

async function main() {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-theme-dev-'));
  try {
    const source = path.join(__dirname, '../launcher_flutter/examples/html-full-theme');
    fs.cpSync(source, temp, {recursive: true});
    const result = validate(temp);
    assert.equal(result.files.size, 6);
    assert.equal(result.files.has('README.md'), false);
    assert.equal(result.theme.schema, 1);
    const output = path.join(temp, 'theme.zip');
    fs.writeFileSync(output, zip(result.files));
    const server = previewServer(temp);
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try {
      const base = `http://127.0.0.1:${server.address().port}`;
      const html = await (await fetch(base)).text();
      assert.match(html, /__whale\/mock.js/);
      assert.match(html, /location.reload/);
      const before = await (await fetch(`${base}/__whale/version`)).json();
      fs.appendFileSync(path.join(temp, 'ui/style.css'), '\n/* edited */');
      const after = await (await fetch(`${base}/__whale/version`)).json();
      assert.notEqual(before, after);
      assert.equal((await fetch(`${base}/README.md`)).status, 404);
      assert.equal((await fetch(`${base}/ui/style.css`)).status, 200);
    } finally {await new Promise(resolve => server.close(resolve));}
    // Python's standard ZIP implementation independently checks directory, CRC and payload.
    execFileSync('python', ['-c',
      'import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; assert len(z.namelist())==6; assert z.read("theme.json")', output]);
    const themePath = path.join(temp, 'theme.json');
    const theme = result.theme;
    fs.writeFileSync(themePath, JSON.stringify({...theme, schema: 2}));
    assert.throws(() => validate(temp), /Schema 1/);
    fs.writeFileSync(themePath, JSON.stringify(theme));
    for (const assets of [['../escape.css'], ['ui/style.css', 'ui/style.css'], ['ui/missing.css'], ['ui/app.exe']]) {
      fs.writeFileSync(themePath, JSON.stringify({...theme, ui: {...theme.ui, assets}}));
      assert.throws(() => validate(temp));
    }
    fs.writeFileSync(themePath, JSON.stringify(theme));
    fs.writeFileSync(path.join(temp, 'ui/style.css'), Buffer.from([0xff]));
    assert.throws(() => validate(temp));
    const emitted = [];
    const window = {dispatchEvent: event => emitted.push(event)};
    vm.runInNewContext(fs.readFileSync(path.join(__dirname,
      '../launcher_flutter/examples/theme-dev/mock-sdk.js'), 'utf8'),
    {window, CustomEvent: function(type, options) {this.type = type; this.detail = options.detail;}});
    assert.match((await window.whale.ready()).version, /preview/);
    assert.equal(await window.whale.theme.ready(), null);
    let count = 0;
    const stop = window.whale.events.on('runtime.changed', value => {
      assert.equal(value.running, true); assert.equal(Object.isFrozen(value), true); count++;
    });
    window.whalePreview.setRuntime({running: true});
    stop();
    window.whalePreview.setRuntime({running: false});
    assert.equal(count, 1);
    await window.whale.navigation.openNative('settings');
    assert.equal(emitted[0].detail.page, 'settings');
    assert.equal((await window.whale.navigation.getCurrent()).page, 'settings');
    const navigation = [];
    const stopNavigation = window.whale.events.on('navigation.changed', value => {
      assert.equal(Object.isFrozen(value), true);
      navigation.push(value.page);
    });
    await window.whale.navigation.navigate('themes');
    await window.whale.navigation.navigate('themes');
    assert.equal((await window.whale.navigation.getCurrent()).page, 'themes');
    assert.deepEqual(navigation, ['themes']);
    stopNavigation();
    await window.whale.navigation.navigate('status');
    assert.deepEqual(navigation, ['themes']);
    await assert.rejects(window.whale.navigation.navigate('invalid'), {code: 'INVALID_PARAMS'});
    await assert.rejects(window.whale.navigation.openNative('invalid'), {code: 'INVALID_PARAMS'});
    const colorDir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-theme-color-'));
    fs.cpSync(path.join(__dirname, '../launcher_flutter/examples/color-theme'), colorDir, {recursive: true});
    const colorServer = previewServer(colorDir);
    await new Promise(resolve => colorServer.listen(0, '127.0.0.1', resolve));
    try {
      const colorHtml = await (await fetch(`http://127.0.0.1:${colorServer.address().port}/`)).text();
      assert.match(colorHtml, /Schema 1 token preview/);
      assert.match(colorHtml, /accent/);
    } finally { await new Promise(resolve => colorServer.close(resolve)); fs.rmSync(colorDir, {recursive: true, force: true}); }
    console.log('Theme developer tooling tests passed');
  } finally {fs.rmSync(temp, {recursive: true, force: true});}
}
main().catch(error => {console.error(error); process.exitCode = 1;});
