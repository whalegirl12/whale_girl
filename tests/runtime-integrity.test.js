'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { inventory, verify } = require('../scripts/runtime-integrity');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-runtime-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  for (const rel of ['node.exe', 'python/python.exe', 'python/python312.zip', 'ffmpeg/bin/ffmpeg.exe', 'runtime-id.txt']) {
    fs.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
    fs.writeFileSync(path.join(root, rel), rel);
  }
  const hashes = inventory(root);
  fs.writeFileSync(path.join(root, 'manifest.json'), JSON.stringify({
    node: { sha256: hashes['node.exe'] },
    python: { sha256: hashes['python/python.exe'] },
    ffmpeg: { sha256: hashes['ffmpeg/bin/ffmpeg.exe'] },
  }));
  fs.writeFileSync(path.join(root, 'files.sha256.json'), JSON.stringify(inventory(root)));
  return root;
}

test('完整运行库可离线核对，Python 字节码不影响校验', (t) => {
  const root = fixture(t);
  fs.mkdirSync(path.join(root, 'python/__pycache__'));
  fs.writeFileSync(path.join(root, 'python/__pycache__/local.pyc'), 'local path');
  assert.equal(verify(root), 6);
});

test('缺少标准库压缩包时阻止打包', (t) => {
  const root = fixture(t);
  fs.unlinkSync(path.join(root, 'python/python312.zip'));
  assert.throws(() => verify(root), /缺少文件：python\/python312.zip/);
});

test('二进制变化或增加未登记文件时阻止打包', (t) => {
  const root = fixture(t);
  fs.writeFileSync(path.join(root, 'node.exe'), 'changed');
  assert.throws(() => verify(root), /文件校验失败：node.exe/);
  fs.writeFileSync(path.join(root, 'node.exe'), 'node.exe');
  fs.writeFileSync(path.join(root, 'python/unexpected.pyd'), 'extra');
  assert.throws(() => verify(root), /未登记文件：python\/unexpected.pyd/);
});

test('清单与主程序哈希不一致时阻止打包', (t) => {
  const root = fixture(t);
  fs.writeFileSync(path.join(root, 'manifest.json'), '{}');
  fs.writeFileSync(path.join(root, 'files.sha256.json'), JSON.stringify(inventory(root)));
  assert.throws(() => verify(root), /版本清单不匹配：node/);
});
