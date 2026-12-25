'use strict';

/**
 * 表情包库存离线读取 CLI（兼容入口，不是死代码）。
 *
 * 历史 WPF 启动器 `launcher/StickerLibrary.cs:26` 仍通过子进程执行
 *   node src/services/stickerLibraryLocal.js <action> <category>
 * 并把 stdout 整个当 JSON 解析。Flutter 启动器已改用
 * `launcher_flutter/scripts/local-stickers.cjs` 直读 adapters，但旧启动器仍在服役，
 * 所以保留本文件、参数顺序与单行 JSON 输出；不要往 stdout 打日志，也不要删除。
 * 动作：inventory（默认，列出库存）、open（解析某个分类目录）；失败时 stdout 回
 * `{ok:false,error}` 且退出码为 1。根目录默认仓库根；仅测试夹具可用
 * WHALE_STICKER_LIBRARY_ROOT 指向临时目录（WPF 启动器不设置它）。
 */

const fs = require('node:fs');
const path = require('node:path');
const stickers = require('../adapters/stickers');

function run(root, action, key) {
  const file = require('../infra/configPath').configPath(root);
  let config = { root };
  try {
    config = { ...JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '')), root };
  } catch (err) {
    if (err.code !== 'ENOENT') throw new Error('无法读取 config.json');
  }
  const dir = stickers.stickerDir(config, root);
  const categories = Object.entries(stickers.EMOTIONS).map(([key, label]) => ({ key, label }));
  for (const { label } of stickers.readExtraCategories(config, root)) {
    categories.push({ key: stickers.extraKey(label), label });
  }
  if (action === 'open') {
    const selected = categories.find(category => category.key === key);
    if (!selected) throw new Error('请先选择一个有效分类');
    return { ok: true, dir: stickers.safeDirectory(path.join(dir, selected.label)) };
  }
  if (action !== 'inventory') throw new Error('未知的图库操作');
  const emotions = categories.map(category => {
    const items = stickers.categoryImages(dir, category.key).flatMap(file => {
      try {
        return [{ id: path.relative(dir, file).split(path.sep).join('/'),
          path: file, version: fs.statSync(file).mtimeMs }];
      } catch (err) {
        if (err.code === 'ENOENT') return [];
        throw err;
      }
    });
    return { ...category, items, count: items.length };
  });
  return { ok: true, dir, emotions, enabled: stickers.isOn(config),
    collectReceived: config.sticker?.collectReceived === true,
    configuredDir: config.sticker?.dir || '', testChat: config.sticker?.testChat || '文件传输助手',
    demandChance: Number.isFinite(Number(config.sticker?.demandChance))
      ? Math.min(1, Math.max(0, Number(config.sticker.demandChance))) : 0.7,
    ensureSend: [true, 1, 'true', '1', 'on', 'yes'].includes(
      typeof config.sticker?.ensureSend === 'string' ? config.sticker.ensureSend.toLowerCase() : config.sticker?.ensureSend) };
}

if (require.main === module) {
  const root = process.env.WHALE_STICKER_LIBRARY_ROOT
    ? path.resolve(process.env.WHALE_STICKER_LIBRARY_ROOT)
    : path.resolve(__dirname, '../..');
  try {
    process.stdout.write(JSON.stringify(run(root, process.argv[2], process.argv[3])));
  } catch (err) {
    process.stdout.write(JSON.stringify({ ok: false, error: err.message }));
    process.exitCode = 1;
  }
}

module.exports = { run };
