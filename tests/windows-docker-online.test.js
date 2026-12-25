'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync, spawnSync } = require('node:child_process');
const { build } = require('../scripts/build-windows-docker');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-online-test-'));
try {
  const zip = path.join(tmp, 'online.zip');
  const result = build(zip);
  assert(result.bytes < 5_000_000);
  const unpack = path.join(tmp, 'unpacked');
  fs.mkdirSync(unpack);
  // Windows runner images ship different tar builds; use Python's standard
  // zip reader so the test checks the ZIP format itself rather than tar's
  // optional ZIP compatibility layer.
  execFileSync('python', ['-c', 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])', zip, unpack]);
  assert(!fs.existsSync(path.join(unpack, 'whale-image.tar')));
  const manifest = JSON.parse(fs.readFileSync(path.join(unpack, 'bundle.json')));
  assert(manifest.files.length > 300);
  const recipe = fs.readFileSync(path.join(unpack, 'source/Dockerfile'), 'utf8');
  assert(recipe.includes('COPY payload/ /payload/'));
  assert(!recipe.includes('COPY . .'));
  assert(!recipe.includes('ARG WECHAT_DEB_URL\n'));
  if (process.platform === 'win32') {
    const wrapper = path.join(tmp, 'run.ps1');
    const fake = `function global:docker {
      $global:LASTEXITCODE = 0
      if ($args[0] -eq 'info') { 'linux'; return }
      if ($args -contains 'pairing') { '{"ok":true,"result":{"pairingKey":"fixture-key"}}'; return }
      if ($args[0] -eq 'image') { return }
      if ($args[0] -eq 'build') { 'fixture build'; return }
    }
    & $args[0]
    exit $LASTEXITCODE
    `;
    fs.writeFileSync(wrapper, fake);
    for (const file of ['windows-install.ps1', 'windows-start.ps1']) {
      const run = spawnSync('powershell.exe', ['-NoProfile', '-File', wrapper, path.join(unpack, file)], { encoding:'utf8', env: {...process.env, PSModulePath:undefined} });
      assert.equal(run.status, 0, run.stdout + run.stderr);
      assert(run.stdout.includes(file.includes('install') ? 'Installation finished' : 'Pairing key: fixture-key'), file + ': ' + run.stdout + run.stderr);
    }
    fs.appendFileSync(path.join(unpack, 'source/Dockerfile'), '\n# tampered');
    const fail = spawnSync('powershell.exe', ['-NoProfile', '-File', wrapper, path.join(unpack, 'windows-install.ps1')], { encoding:'utf8', env:{...process.env, PSModulePath:undefined} });
    assert.equal(fail.status, 1);
    assert(fail.stdout.includes('checksum mismatch'));
  }
  console.log('Windows online ZIP: size, contents, PowerShell success and tamper rejection passed.');
} finally { fs.rmSync(tmp, { recursive:true, force:true }); }
