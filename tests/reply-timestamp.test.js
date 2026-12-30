'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { stripInternalTimestamps } = require('../src/core/text');
const { buildTurns } = require('../src/core/context');

test('私聊历史与当前按需带 [MM-DD HH:mm] 时间戳，群聊不注入，原始 ts 不修改', () => {
  const msg = { chatType: 'private', chatId: 'test', senderId: 'peer', text: '现在', ts: 1800000000000 };
  const history = [{ role: 'user', text: '之前', ts: msg.ts - 86400000 }];
  const turns = buildTurns(msg, history);
  const body = JSON.stringify(turns);
  assert.match(body, /\[\d{2}-\d{2} \d{2}:\d{2}\] 之前/, '跨天的历史消息要带时间戳');
  assert.match(body, /\[\d{2}-\d{2} \d{2}:\d{2}\] 现在/, '当前消息带时间戳');
  assert.equal(msg.ts, 1800000000000, '原始 ts 不改');

  const group = buildTurns({ ...msg, chatType: 'group' }, history);
  assert.doesNotMatch(JSON.stringify(group), /\[\d{2}-\d{2} \d{2}:\d{2}\]/, '群聊事件资料不注入时间戳');
});

test('超长群聊历史压缩仍能解析事件，不因 history 参数遮蔽模块而崩溃', () => {
  const history = Array.from({ length: 160 }, (_, i) => ({ role: 'user', uid: String(i),
    name: '参与者', text: '长历史内容'.repeat(300), ts: 1800000000000 + i }));
  const turns = buildTurns({ chatType: 'group', chatId: 'test', senderId: 'peer', text: '当前问题' }, history);
  assert.match(turns[0].content, /当前问题/);
  assert.match(turns[0].content, /更早的对话/);
});

test('去掉模型复制的内部行首时间标记，不删除正常时间回答', () => {
  assert.equal(stripInternalTimestamps('[11-06 20:49] hi'), 'hi');
  assert.equal(stripInternalTimestamps('[2026-11-06 20:49:01] hi\n[11-06 20:50] 好呀'), 'hi\n好呀');
  assert.equal(stripInternalTimestamps('现在是20:49，明天11月7日见'), '现在是20:49，明天11月7日见');
  assert.equal(stripInternalTimestamps('格式示例：[11-06 20:49] hi'), '格式示例：[11-06 20:49] hi');
});
