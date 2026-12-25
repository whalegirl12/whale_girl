'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { run } = require('../src/services/stickerLibraryLocal');
const stickers = require('../src/adapters/stickers');

const CLI = path.join(__dirname, '..', 'src', 'services', 'stickerLibraryLocal.js');

test('离线打开指定分类，拖进文件夹后仅在对应分类显示', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-local-stickers-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ sticker: { dir: '图库' } }));
  const before = run(root, 'inventory');
  assert.equal(before.enabled, false);
  assert.deepEqual(before.emotions.map(category => category.key), Object.keys(stickers.EMOTIONS));
  assert.equal(fs.existsSync(before.dir), false, '浏览不创建目录');
  const { dir } = run(root, 'open', 'angry');
  assert.equal(dir, path.join(root, '图库', '炸毛'));
  fs.writeFileSync(path.join(dir, '表情.gif'), Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64'));
  const after = run(root, 'inventory');
  assert.deepEqual(after.emotions.map(category => category.count),
    Object.keys(stickers.EMOTIONS).map(key => key === 'angry' ? 1 : 0));
  assert.equal(after.emotions.find(category => category.key === 'angry').items[0].id, '炸毛/表情.gif');
  assert.throws(() => run(root, 'open', 'x:../escape'), /有效分类/);
  assert.equal(fs.existsSync(path.join(root, 'data', 'memory')), false);
});

test('M-09 兼容入口：WPF 启动器按 CLI 子进程调用，stdout 是单行 JSON', t => {
  // launcher/StickerLibrary.cs 通过子进程执行 `node stickerLibraryLocal.js <action> <category>`，
  // 并把 stdout 整个 JSON.parse：这里锁定参数顺序、输出形状与失败退出码。
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-local-stickers-cli-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ sticker: { dir: '图库' } }));
  const call = (args) => spawnSync(process.execPath, [CLI, ...args], {
    env: { ...process.env, WHALE_STICKER_LIBRARY_ROOT: root }, encoding: 'utf8',
  });

  const inventory = call(['inventory']);
  assert.equal(inventory.status, 0, inventory.stderr);
  assert.equal(inventory.stdout.trim().split('\n').length, 1, 'stdout 只能有一行 JSON，探针/日志不能混进来');
  const payload = JSON.parse(inventory.stdout);
  assert.equal(payload.ok, true);
  assert.equal(payload.dir, path.join(root, '图库'));
  assert.deepEqual(payload.emotions.map(category => category.key), Object.keys(stickers.EMOTIONS));
  assert.equal(fs.existsSync(path.join(root, '图库')), false, 'inventory 只读，不创建目录');

  const opened = call(['open', 'angry']);
  assert.equal(opened.status, 0, opened.stderr);
  assert.equal(JSON.parse(opened.stdout).dir, path.join(root, '图库', '炸毛'));

  const rejected = call(['open', 'x:../escape']);
  assert.equal(rejected.status, 1);
  assert.deepEqual(JSON.parse(rejected.stdout), { ok: false, error: '请先选择一个有效分类' });
});
