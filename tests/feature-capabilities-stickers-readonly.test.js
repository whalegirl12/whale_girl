'use strict';

/**
 * C-09：stickers.status@1 声明 sideEffect:none，就不得经由能力调用写磁盘。
 * StickerService.status() 原本顺手 ensureDiscovered() 写 data/sticker-categories.json；
 * 能力层用只读视图屏蔽写入钩子，发现/登记仍由维护任务与显式 ensureDiscovered 负责。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { StickerService } = require('../src/services/stickerService');
const { createFeatureCapabilities } = require('../src/services/features');
const { UnifiedCapabilityDispatcher } = require('../src/services/unifiedCapabilityDispatcher');
const { readExtraCategories, stickerDir } = require('../src/adapters/stickers');
const registry = require('../src/services/pluginProtocolRegistry.json');

function fixture(t, { enabled = true } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-cap-stickers-ro-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  const config = {
    root: dir,
    paths: { dataDir: path.join(dir, 'data') },
    features: { stickers: enabled },
    sticker: {},
  };
  const stickersRoot = stickerDir(config, config.root);
  fs.mkdirSync(path.join(stickersRoot, '恼怒'), { recursive: true });
  fs.writeFileSync(path.join(stickersRoot, '恼怒', 'a.gif'), Buffer.from('GIF89a-fixture'));
  const service = new StickerService(config, { logger: null });
  const runtime = { config, stickerService: service };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  const categoryFile = path.join(config.paths.dataDir, 'sticker-categories.json');
  return { config, service, dispatcher, stickersRoot, categoryFile };
}

test('stickers.status@1 声明为无副作用、免同意', () => {
  assert.equal(registry.calls['stickers.status@1'].sideEffect, 'none');
  assert.equal(registry.calls['stickers.status@1'].requiresConsent, false);
});

test('stickers.status@1 不写 sticker-categories.json，不触发发现落盘', async t => {
  const { dispatcher, categoryFile, config, stickersRoot } = fixture(t);
  assert.equal(fs.existsSync(categoryFile), false, '前置：尚未登记分类');

  const out = await dispatcher.invokeHost('stickers.status@1', {});
  assert.equal(out.status.ok, true);
  assert.equal(out.status.enabled, true);
  assert.equal(fs.existsSync(categoryFile), false, '能力读取不能创建分类登记文件');
  assert.deepEqual(readExtraCategories(config, config.root), []);

  // 再新建一个目录后重复调用：仍然不写盘，磁盘状态保持不变。
  fs.mkdirSync(path.join(stickersRoot, '惊喜'), { recursive: true });
  await dispatcher.invokeHost('stickers.status@1', {});
  assert.equal(fs.existsSync(categoryFile), false);
  assert.deepEqual(readExtraCategories(config, config.root), []);
});

test('发现功能保留：显式 ensureDiscovered 仍会登记新分类，之后能力读取保持纯读', async t => {
  const { dispatcher, categoryFile, config, service } = fixture(t);
  // 维护任务（_runMaintenance）与启动器轮询走的就是这个显式发现入口。
  const added = service.ensureDiscovered();
  assert.deepEqual(added, ['恼怒']);
  assert.equal(fs.existsSync(categoryFile), true);
  assert.deepEqual(readExtraCategories(config, config.root).map(item => item.label), ['恼怒']);

  const before = fs.readFileSync(categoryFile, 'utf8');
  const stat = fs.statSync(categoryFile);
  const out = await dispatcher.invokeHost('stickers.status@1', {});
  const raw = out.status;
  assert.equal(raw.ok, true);
  assert.ok(raw.emotions.some(item => item.label === '恼怒'), '只读状态仍能展示已登记分类');
  assert.equal(fs.readFileSync(categoryFile, 'utf8'), before);
  assert.equal(fs.statSync(categoryFile).mtimeMs, stat.mtimeMs);
});

test('功能关闭时 stickers.status@1 返回禁用视图且不写盘', async t => {
  const { dispatcher, categoryFile } = fixture(t, { enabled: false });
  const out = await dispatcher.invokeHost('stickers.status@1', {});
  assert.deepEqual(out.status, { ok: true, enabled: false, jobs: [] });
  assert.equal(fs.existsSync(categoryFile), false);
});
