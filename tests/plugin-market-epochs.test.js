'use strict';

// C-06 / M-11：市场复验脚本必须按清单声明的代次判断兼容性，不能把合法的
// appEpoch=2（正式 1.x）插件在默认 appEpoch=1 下误报为 app_version_incompatible。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { verifyEntry, verifyMarket } = require('../scripts/verify-market-plugins');

const plugin = (id, extra = {}) => ({
  format: 'whale-plugin/1', level: 4, id, name: id, author: 'test', version: '1.0.0',
  minAppVersion: '4.3.0', description: 'epoch fixture', entry: 'plugin.js', runtime: 'node-full',
  provides: { 'tool.run@1': { mode: 'tool', scope: 'manual' } }, calls: [], ...extra,
});

function market(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-market-epochs-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  fs.mkdirSync(path.join(root, 'packages'));
  return root;
}

function pack(root, name, body = 'zip-bytes') {
  fs.writeFileSync(path.join(root, 'packages', name), body);
  return {
    path: `packages/${name}`,
    sha256: crypto.createHash('sha256').update(body).digest('hex'),
    bytes: Buffer.byteLength(body),
  };
}

const entry = (manifest, record) => ({ manifest, manifestSha256: 'a'.repeat(64), package: record, display: {} });

test('只声明 epoch 2 的合法插件不再被默认 epoch 1 误报，真正不兼容的仍被拒', (t) => {
  const root = market(t);
  const legal = plugin('formal-only', { appEpoch: 2, minAppVersion: '1.0.0' });
  const legalRecord = pack(root, 'formal-only-1.0.0.zip');
  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([
    entry(legal, legalRecord),
    entry(plugin('formal-future', { appEpoch: 2, minAppVersion: '99.0.0' }), pack(root, 'formal-future-1.0.0.zip')),
  ]));

  const report = verifyMarket(root, { appVersion: '4.9.0' });
  assert.equal(report.checked, 2);
  assert.equal(report.compatible, 1);
  assert.deepEqual(report.incompatible.map(row => row.id), ['formal-future']);
  assert.match(report.incompatible[0].reasons.join('；'), /app_version_incompatible/);

  // 显式钉住宿主代次时仍按那一个代次判定：epoch 1 宿主本来就不能装 epoch 2 清单。
  const pinned = verifyEntry(entry(legal, legalRecord), { market: root, appVersion: '4.9.0', appEpoch: 1 });
  assert.equal(pinned.ok, false);
  assert.match(pinned.reasons.join('；'), /app_version_incompatible/);
  const formalHost = verifyEntry(entry(legal, legalRecord), { market: root, appVersion: '1.0.0', appEpoch: 2 });
  assert.equal(formalHost.ok, true);
});

test('appCompatibility 多代声明按各自代次验证，区间上界仍生效', (t) => {
  const root = market(t);
  const dual = plugin('dual-range', {
    appCompatibility: [
      { appEpoch: 1, minAppVersion: '4.1.5' },
      { appEpoch: 2, minAppVersion: '1.0.0', maxAppVersion: '1.0.9' },
    ],
  });
  const dualRecord = pack(root, 'dual-range-1.0.0.zip');
  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([entry(dual, dualRecord)]));

  // 4.x 宿主命中 epoch 1 的开放上界；1.x 宿主命中 epoch 2 的闭合区间。
  assert.equal(verifyMarket(root, { appVersion: '4.9.0' }).compatible, 1);
  assert.equal(verifyMarket(root, { appVersion: '1.0.9' }).compatible, 1);
  // 1.1.0 不在 epoch 2 的区间内，epoch 1 分支也不匹配 1.x 版本号。
  const tooNew = verifyMarket(root, { appVersion: '1.1.0' });
  assert.equal(tooNew.compatible, 0);
  assert.match(tooNew.incompatible[0].reasons.join('；'), /app_version_incompatible/);

  // 区间已过期、且没有其他代次可命中时仍然报不兼容。
  const stale = verifyEntry(entry(plugin('stale-range', {
    appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.5', maxAppVersion: '4.2.0' }],
  }), pack(root, 'stale-range-1.0.0.zip')), { market: root, appVersion: '4.9.0' });
  assert.equal(stale.ok, false);
  assert.match(stale.reasons.join('；'), /app_version_incompatible/);
});

test('市场复验与 validateManifest 共用版本格式/epoch 规则，非法声明不被代次兜底掩盖', (t) => {
  const root = market(t);
  const badEpoch = plugin('bad-epoch', { appEpoch: 3, minAppVersion: '1.0.0' });
  const badRange = plugin('bad-range', { appCompatibility: [{ appEpoch: 2, minAppVersion: '1.0.0', maxAppVersion: 'abc' }] });
  const twoSegment = plugin('two-segment', { version: '1.0', appEpoch: 2, minAppVersion: '1.0.0' });
  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([
    entry(badEpoch, pack(root, 'bad-epoch-1.0.0.zip')),
    entry(badRange, pack(root, 'bad-range-1.0.0.zip')),
    entry(twoSegment, pack(root, 'two-segment-1.0.0.zip')),
  ]));
  const report = verifyMarket(root, { appVersion: '4.9.0' });
  const reasons = Object.fromEntries(report.incompatible.map(row => [row.id, row.reasons.join('；')]));
  assert.equal(report.compatible, 0);
  assert.match(reasons['bad-epoch'], /manifest_app_epoch_invalid/);
  assert.match(reasons['bad-range'], /manifest_app_compatibility_invalid/);
  assert.match(reasons['two-segment'], /manifest_version_invalid/);
});
