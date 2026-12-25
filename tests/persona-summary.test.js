'use strict';

/**
 * L-06：主题人设编辑器从 /api/persona 的 summary 读取 emojiChance；
 * 摘要必须暴露存储值（与原生页从 config.chat.emojiChance 回退的口径一致）。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const personaStore = require('../src/persona/store');

function config(overrides = {}) {
  return {
    persona: { emojiLevel: '正常', name: '鲸鲸', age: 23, job: '', appearance: '', personality: '', background: '', customPrompt: '' },
    chat: { emojiChance: 0.42, privateMaxChars: 140, groupMaxChars: 70, maxBubbles: 2, historyTurns: 200, groupHistoryTurns: 150 },
    links: { enabled: true },
    group: { freeChat: false, mutedGroups: [] },
    ...overrides,
  };
}

test('personaStore.summary 暴露 emojiChance 数值，与存储口径一致', () => {
  const s = personaStore.summary(config());
  assert.equal(s.emojiChance, 0.42);
  assert.equal(typeof s.emojiChance, 'number');
  // 原字段仍在
  assert.equal(s.emoji, '正常');
  assert.equal(s.maxBubbles, 2);
});

test('personaStore.summary 在未配置或非法 emojiChance 时给出 0，不返回 NaN/undefined', () => {
  const missing = config();
  delete missing.chat.emojiChance;
  assert.equal(personaStore.summary(missing).emojiChance, 0);
  const bad = config();
  bad.chat.emojiChance = 'not-a-number';
  assert.equal(personaStore.summary(bad).emojiChance, 0);
});
