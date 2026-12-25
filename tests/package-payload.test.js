'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { documents, plan, stage, verifyDocuments } = require('../scripts/package-payload');

const root = path.resolve(__dirname, '..');

test('each platform package declares only its required help and legal documents', () => {
  const windows = documents('windows');
  for (const file of ['docs/插件免责声明.md', 'docs/插件下载指南.md', 'docs/插件市场规范.md', 'docs/NOTICE.md', 'docs/PRIVACY.md']) {
    assert.ok(windows.includes(file), file);
  }
  for (const file of ['docs/BUGS.md', 'docs/CHANGELOG.md', 'docs/记忆系统.md', 'docs/打包与签名.md', 'docs/README.en.md']) {
    assert.ok(!windows.includes(file), file);
  }
  assert.ok(documents('linux-server').includes('docs/linux-deployment.md'));
  assert.ok(!documents('linux-server').some(file => file.endsWith('CHANGELOG.md')));
  assert.ok(!documents('docker').some(file => file.endsWith('CHANGELOG.md')));
  assert.ok(!documents('docker').some(file => file.startsWith('docs/插件')));
  assert.throws(() => documents('macos'), /未知安装包类型/);
});

test('platform payload plans include runtime dependencies and exclude other systems', () => {
  const windows = new Set(plan('windows').map(file => file.target));
  assert.ok(windows.has('docs/插件免责声明.md'));
  assert.ok(!windows.has('docs/记忆系统.md'));
  assert.ok(!windows.has('bridge_linux/cli.py'));
  assert.ok(!windows.has('tools/remote-console/linux-adapter.js'));

  for (const profile of ['linux-server', 'linux-desktop', 'docker']) {
    const payload = new Set(plan(profile).map(file => file.target));
    for (const file of ['server.js', 'src/app.js', 'bridge_linux/cli.py', 'linux/bin/whale-linux',
      'linux/scripts/plugin-manager.js', 'scripts/check-platform-update.js', 'scripts/migrate-memory.js',
      'tools/remote-console/linux-adapter.js', 'installer/linux/selkies/start.sh',
      'installer/linux/selkies/install.sh', 'config/plugin-contract.json', 'assets/slang.txt']) {
      assert.ok(payload.has(file), `${profile} missing ${file}`);
    }
    assert.ok(payload.has('bridge/ffmpeg_runtime.py'));
    assert.ok(!payload.has('bridge/__main__.py'));
    assert.ok(!payload.has('vendor/wechatauto/README.md'));
    assert.ok(!payload.has('scripts/release-check.js'));
  }
  assert.ok(!new Set(plan('docker').map(file => file.target)).has('WhaleLauncher.exe'));
  assert.ok(new Set(plan('linux-desktop').map(file => file.target)).has('launcher_flutter/scripts/local-stickers.cjs'));
});

test('Windows document staging rejects missing or extra document files', t => {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-package-payload-'));
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  const docs = path.join(target, 'docs');
  fs.mkdirSync(docs);
  const expected = documents('windows').map(file => path.basename(file));
  expected.push('LICENSE');
  for (const file of expected) fs.writeFileSync(path.join(docs, file), 'fixture');
  assert.equal(verifyDocuments('windows', target).documents, expected.length);
  fs.writeFileSync(path.join(docs, 'BUGS.md'), 'not for release');
  assert.throws(() => verifyDocuments('windows', target), /白名单不一致/);
});

test('staging produces the exact Windows document allowlist and rejects overlapping paths', t => {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-package-payload-'));
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  const docs = path.join(target, 'payload');
  assert.equal(stage('windows', docs, root).documents, documents('windows').length);
  assert.equal(verifyDocuments('windows', docs).documents, documents('windows').length + 1);
  assert.throws(() => stage('windows', path.join(root, 'not-a-payload')), /不可重叠/);
});

test('Linux server stage contains only Linux runtime files and its documentation allowlist', t => {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-linux-server-payload-'));
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  const result = stage('linux-server', path.join(target, 'payload'), root);
  assert.equal(result.documents, documents('linux-server').length);
  const payload = path.join(target, 'payload');
  const markdown = fs.readdirSync(path.join(payload, 'docs'), { recursive: true })
    .filter(file => String(file).endsWith('.md'))
    .map(file => 'docs/' + String(file).replaceAll('\\', '/'))
    .sort();
  assert.deepEqual(markdown, documents('linux-server').sort());
  assert.deepEqual(fs.readdirSync(path.join(payload, 'bridge')), ['ffmpeg_runtime.py']);
  for (const absent of ['vendor', 'runtime', 'launcher_flutter', 'tests', 'docs/CHANGELOG.md', 'docs/插件免责声明.md']) {
    assert.equal(fs.existsSync(path.join(payload, absent)), false, absent);
  }
  assert.equal(fs.existsSync(path.join(payload, 'linux/bin/whale-linux')), true);
  assert.equal(fs.existsSync(path.join(payload, 'bridge_linux/supervisor.py')), true);
  assert.equal(fs.existsSync(path.join(payload, 'tools/remote-console/linux-adapter.js')), true);
});
