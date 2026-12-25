"use strict";
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { readSnapshot, saveLocalConfiguration } = require('../../src/services/launcherSnapshot');
(async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-flutter-local-'));
  try {
    fs.mkdirSync(path.join(root, 'data'));
    const snapshot = readSnapshot(root, {});
    assert.equal(snapshot['/api/config'].ok, true);
    assert.equal(snapshot['/api/persona'].ok, true);
    assert.equal(snapshot['/api/settings'].ok, true);
    let saved = await saveLocalConfiguration(root, { path: '/api/config', body: { patch: {
      'reminder.enabled': true, 'reminder.maxPerDay': 7,
      'sticker.demandChance': 0.42, 'wechat.accountGuard': true,
    } } }, {});
    assert.equal(saved.ok, true);
    saved = await saveLocalConfiguration(root, { path: '/api/persona', body: {
      name: '离线测试', age: 24, background: '离线背景', customPrompt: '测试提示词',
    } }, {});
    assert.equal(saved.ok, true);
    const loaded = readSnapshot(root, {});
    assert.equal(loaded['/api/config'].config.reminder.maxPerDay, 7);
    assert.equal(loaded['/api/config'].config.sticker.demandChance, 0.42);
    assert.equal(loaded['/api/persona'].persona.name, '离线测试');
    assert.equal(loaded['/api/persona'].persona.background, '离线背景');
    assert.equal(fs.existsSync(path.join(root, 'data/persona.json')), true);
    const testSecret = ['isolated', process.pid, Date.now()].join('-');
    saved = await saveLocalConfiguration(root, { path: '/api/config', body: { patch: {
      'websearch.deepseek.apiKey': testSecret,
      'plugins.disclaimer.acknowledged': true,
      'plugins.disclaimer.documentHash': 'a'.repeat(64),
    } } }, {});
    assert.equal(saved.ok, true);
    assert.equal(readSnapshot(root, {})['/api/config'].config.plugins.disclaimer.documentHash, 'a'.repeat(64));
    saved = await saveLocalConfiguration(root, { path: '/api/config/clear-secrets', body: {
      paths: ['websearch.deepseek.apiKey'],
    } }, {});
    assert.equal(saved.ok, true);
    assert.equal(readSnapshot(root, {})['/api/config'].secrets['websearch.deepseek.apiKey'], false);
    const report = require('./diagnostic-report.cjs');
    const redacted = report.collect(root, {
      logs: `apiKey=${testSecret} wxid_testaccount 13812345678`,
      status: { ok: true, apiKey: testSecret, port: 8787 },
      doctor: `doctor apiKey=${testSecret}`,
    });
    const text = JSON.stringify(redacted);
    assert.equal(text.includes(testSecret), false);
    assert.equal(text.includes('wxid_testaccount'), false);
    assert.equal(text.includes('13812345678'), false);
    assert.equal(text.includes('status-redacted.json'), true);
    assert.equal(text.includes('doctor.txt'), true);
    assert.equal(text.includes('report.json'), true);

  } finally { fs.rmSync(root, { recursive: true, force: true }); }
})().catch(() => { process.exitCode = 1; });
