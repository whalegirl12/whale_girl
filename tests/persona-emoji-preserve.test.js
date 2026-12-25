'use strict';

/**
 * 只保存其他项（Flutter 原生人设页不发送 emoji 档位）不能把当前档位清空。
 * 显式 emoji:'' 才表示清空；完整保存与重启仍以落盘档位为准。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const persona = require('../src/persona/store');

function configFor(dir, emojiLevel = '多') {
  return {
    paths: { dataDir: dir },
    persona: {
      name: '鲸鲸', emojiLevel, age: 23, job: '', appearance: '',
      personality: '', background: '', customPrompt: '', sourcePreset: '',
      proactive: true, opinions: true, masterRoast: false,
    },
    chat: {}, group: {}, links: {},
  };
}

test('缺 emoji 的存档或局部补丁保留当前档位，显式空串才清空', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-persona-emoji-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const config = configFor(dir, '多');
  persona.apply(config, { name: '只改了名字', personality: '温柔一些' });
  assert.equal(config.persona.emojiLevel, '多');
  persona.apply(config, { emoji: '关' });
  assert.equal(config.persona.emojiLevel, '关');
  persona.apply(config, { emoji: '' });
  assert.equal(config.persona.emojiLevel, '');
});

test('保存未带 emoji 的补丁后写盘仍保留档位，重启恢复该档位', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-persona-emoji-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const config = configFor(dir, '少');
  persona.save(config, { customPrompt: '新的补充设定' });
  assert.equal(config.persona.emojiLevel, '少');
  const saved = JSON.parse(fs.readFileSync(path.join(dir, 'persona.json'), 'utf8'));
  assert.equal(saved.emoji, '少');
  const restarted = configFor(dir, '正常');
  persona.apply(restarted, persona.load(restarted));
  assert.equal(restarted.persona.emojiLevel, '少');
  assert.equal(persona.summary({ ...restarted, chat: { emojiChance: 0 } }).emoji, '少');
});
