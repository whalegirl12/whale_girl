'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const {execFileSync, spawnSync} = require('node:child_process');
const {validate} = require('../scripts/theme-dev');

const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-fixtures-'));
try {
  for (const name of ['html-full-theme', 'html-light-theme']) {
    const source = path.join(__dirname, '../launcher_flutter/examples', name);
    const result = validate(source);
    assert.equal(result.theme.id, result.manifest.id);
    assert.equal(result.theme.ui.fallback, 'native');
    const html = result.files.get(result.theme.ui.entry).toString('utf8');
    assert.equal(/<script\b[^>]*src=["']app.js/i.test(html), false);
    assert.match(result.files.get(result.theme.ui.script).toString('utf8'), /whale\.theme\.ready\(\)/);
    const output = path.join(temporary, `${name}.zip`);
    execFileSync(process.execPath, [path.join(__dirname, '../scripts/theme-dev.js'), 'pack', source, output]);
    assert.equal(fs.existsSync(output), true);
    const retry = spawnSync(process.execPath, [path.join(__dirname, '../scripts/theme-dev.js'), 'pack', source, output]);
    assert.notEqual(retry.status, 0, 'pack must preserve an existing ZIP');
    execFileSync('python', ['-c',
      'import json,sys,zipfile; z=zipfile.ZipFile(sys.argv[1]); t=json.loads(z.read("theme.json")); u=t["ui"]; expected={"plugin.json","theme.json",u["entry"],u["script"],*u.get("assets",[])}; assert set(z.namelist())==expected; assert z.testzip() is None', output]);
  }
  console.log('Official theme market fixtures passed');
} finally {fs.rmSync(temporary, {recursive: true, force: true});}
