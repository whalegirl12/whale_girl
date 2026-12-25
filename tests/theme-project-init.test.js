'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const {initialize, validate} = require('../scripts/theme-dev');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-standalone-'));
try {
  for (const variant of ['full', 'light', 'minimal', 'color', 'partial']) {
    const project = path.join(temp, `standalone-${variant}`);
    initialize(project, variant);
    assert.equal(validate(project).theme.id, `standalone-${variant}`);
    assert.match(fs.readFileSync(path.join(project, '.whale-dev/whale.d.ts'), 'utf8'), /interface WhaleThemeSDK/);
    const cli = path.join(project, '.whale-dev/theme-dev.js');
    execFileSync(process.execPath, [cli, 'validate', project]);
    const output = path.join(temp, `${variant}.zip`);
    execFileSync(process.execPath, [cli, 'pack', project, output]);
    assert.ok(fs.statSync(output).size > 0);
    assert.throws(() => initialize(project, variant), /refusing overwrite/);
    const local = require(cli).previewServer(project);
    local.listen(0, '127.0.0.1', async () => {
      try {
        const response = await fetch(`http://127.0.0.1:${local.address().port}/__whale/mock.js`);
        assert.equal(response.status, 200);
        assert.match(await response.text(), /Browser preview/);
      } catch (error) { console.error(error); process.exitCode = 1; }
      finally { local.close(); }
    });
  }
  assert.throws(() => initialize(path.join(temp, 'INVALID')), /valid theme ID/);
  const failedProject = path.join(temp, 'cleanup-after-failure');
  const writeFileSync = fs.writeFileSync;
  fs.writeFileSync = (...args) => {
    throw new Error('simulated template write failure');
  };
  try {
    assert.throws(() => initialize(failedProject), /simulated template write failure/);
  } finally {
    fs.writeFileSync = writeFileSync;
  }
  assert.equal(fs.existsSync(failedProject), false, 'failed init must remove its partial directory');
  initialize(failedProject, 'light');
  assert.equal(validate(failedProject).theme.id, 'cleanup-after-failure');
  console.log('Standalone HTML theme creation, validation and packaging passed');
} finally {
  // HTTP callbacks still need their project files, so cleanup follows server completion.
  process.on('exit', () => fs.rmSync(temp, {recursive: true, force: true}));
}
