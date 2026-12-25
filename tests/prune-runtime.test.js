'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { prune } = require('../scripts/prune-runtime');

test('裁剪开发文件时保留截图模块、运行库、动态模块和许可证，重复执行不再删除', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-prune-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const site = path.join(root, 'python/Lib/site-packages');
  const keep = ['numpy/__init__.py', 'numpy/linalg/main.py', 'numpy/random/main.py',
    'numpy.libs/openblas.dll', 'pythonwin/win32ui.pyd', 'win32/lib/win32con.py',
    'win32com/client/dynamic.py', 'winrt/runtime.pyd', 'pysilk/encoder.pyd',
    'pip-1.0.dist-info/licenses/LICENSE.txt', 'numpy-1.0.dist-info/METADATA'];
  const drop = ['PyWin32.chm', 'numpy/f2py/main.py', 'numpy/_core/include/numpy.h',
    'win32/Demos/example.py', 'pip-1.0.dist-info/METADATA', 'pip-1.0.dist-info/RECORD'];
  for (const rel of [...keep, ...drop]) {
    fs.mkdirSync(path.dirname(path.join(site, rel)), { recursive: true });
    fs.writeFileSync(path.join(site, rel), rel);
  }
  const result = prune(root);
  assert.equal(result.bytes, drop.reduce((sum, rel) => sum + Buffer.byteLength(rel), 0));
  for (const rel of keep) assert.equal(fs.readFileSync(path.join(site, rel), 'utf8'), rel);
  for (const rel of drop) assert.equal(fs.existsSync(path.join(site, rel)), false);
  assert.equal(prune(root).bytes, 0);
});

test('非运行库目录会在删除前被拒绝', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-prune-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  assert.throws(() => prune(root), /不是完整的 Windows Python 运行库/);
});
