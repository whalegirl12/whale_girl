'use strict';

/**
 * 记忆 v2 的记录模型（record.js）。
 *
 * 这一层的意义是「一条记忆只有一个答案」：层是字段、动作只有提升/降级/淘汰，
 * 记录按 chat scope 归属于产生它的会话。测试重点：
 *   1. 层的默认值必须由 kind 决定，不能各模块自己算；
 *   2. id 幂等：同一条消息重复写入命中同一个 id；
 *   3. scope 只认 chat: / subject:，旧记录里的跨会话字段读取时被忽略；
 *   4. capRecords 只降级不删除，且不改入参。
 */
const test = require('node:test');
const assert = require('node:assert/strict');

const record = require('../src/memory/record');
const { chatHash } = require('../src/memory/hash');

const CHAT_A = 'wechat:g:aaa';
const HASH_A = chatHash(CHAT_A);

function mk(over = {}) {
  return record.makeRecord({
    kind: 'fact',
    text: '小明不吃香菜',
    ts: 1760000000000,
    subject: 'wxid_x',
    source: { chatId: CHAT_A, messageIds: ['m_1'] },
    ...over,
  });
}

test('层的默认值由 kind 决定，显式 tier 优先', () => {
  assert.equal(mk({ kind: 'message' }).tier, 'S');
  assert.equal(mk({ kind: 'digest' }).tier, 'M');
  assert.equal(mk({ kind: 'event' }).tier, 'M');
  assert.equal(mk({ kind: 'fact' }).tier, 'L');
  assert.equal(mk({ kind: 'relation' }).tier, 'L');
  assert.equal(mk({ kind: 'thread' }).tier, 'L');
  assert.equal(mk({ kind: 'fact', tier: 'M' }).tier, 'M');
  assert.equal(mk({ kind: '不认识的 kind' }).kind, 'fact');
});

test('空文本不产生记录', () => {
  assert.equal(record.makeRecord({ kind: 'fact', text: '   ' }), null);
  assert.equal(record.makeRecord({}), null);
  assert.equal(record.normalizeRecord(null), null);
});

test('id 幂等：同一条消息重复写入命中同一个 id', () => {
  const a = mk();
  const b = mk();
  assert.equal(a.id, b.id);
  const other = mk({ text: '完全不同的内容' });
  assert.notEqual(a.id, other.id);
  // 换消息 id 就是另一条记忆
  const third = mk({ source: { chatId: CHAT_A, messageIds: ['m_2'] } });
  assert.notEqual(a.id, third.id);
});

test('scope 归一化，并按来源 chat 推导默认值', () => {
  assert.equal(mk().scope, `chat:${HASH_A}`);
  assert.equal(record.normalizeScope(`chat:${HASH_A}`), `chat:${HASH_A}`);
  assert.equal(record.normalizeScope('subject:wxid_x'), 'subject:wxid_x');
  assert.equal(record.normalizeScope('随便写的'), '');
  assert.equal(record.normalizeScope({ kind: 'chat', hash: HASH_A }), `chat:${HASH_A}`);
  assert.deepEqual(record.parseScope(`chat:${HASH_A}`), { kind: 'chat', hash: HASH_A });
  assert.deepEqual(record.parseScope('subject:wxid_x'), { kind: 'subject', uid: 'wxid_x' });
});

test('不再记录跨会话 audience：旧数据读取不报错且原样忽略该字段', () => {
  assert.equal('audience' in mk({ audience: 'private' }), false);
  const normalized = record.normalizeRecord({ ...mk(), audience: 'private' });
  assert.equal(normalized.text, '小明不吃香菜');
  assert.equal(normalized.scope, `chat:${HASH_A}`);
  assert.equal('audience' in normalized, false);
});

test('shouldPromote：只认反复提到 / 高置信 / 高重要 / 明确记住', () => {
  const plain = mk({ tier: 'M', confidence: 0.5 });
  assert.equal(record.shouldPromote(plain), false);
  assert.equal(record.shouldPromote({ ...plain, hits: 2 }), true);
  assert.equal(record.shouldPromote({ ...plain, confidence: 0.82 }), true);
  assert.equal(record.shouldPromote({ ...plain, importance: 0.9 }), true);
  assert.equal(record.shouldPromote({ ...plain, pinned: true }), true);
  // 已经是长期 / 短期的不再提升
  assert.equal(record.shouldPromote({ ...plain, tier: 'L' }), false);
  assert.equal(record.shouldPromote({ ...plain, tier: 'S' }), false);
});

test('evictionScore：置顶最稳，越老越弱，被用过加分', () => {
  const now = 1760000000000;
  const base = mk({ ts: now, confidence: 0.5 });
  const old = mk({ ts: now - 180 * 86400000, confidence: 0.5 });
  assert.ok(record.evictionScore(base, now) > record.evictionScore(old, now));
  assert.ok(record.evictionScore({ ...base, pinned: true }, now) > record.evictionScore(base, now));
  assert.ok(record.evictionScore({ ...base, hits: 5 }, now) > record.evictionScore(base, now));
});

test('capRecords：超限只降级不删除，且不改入参', () => {
  const now = 1760000000000;
  const list = [];
  for (let i = 0; i < 5; i += 1) {
    list.push(mk({ text: `事实${i}`, confidence: 0.9 - i * 0.1, ts: now }));
  }
  const before = JSON.stringify(list);
  const out = record.capRecords(list, { cap: 3, tier: 'L', now });
  assert.equal(out.records.length, 5, '不能删记录');
  assert.equal(out.demoted.length, 2);
  assert.equal(out.records.filter((r) => r.state === 'active').length, 3);
  assert.equal(out.records.filter((r) => r.state === 'archived').length, 2);
  // 被降级的是分数最低的两条
  const archivedTexts = out.records.filter((r) => r.state === 'archived').map((r) => r.text).sort();
  assert.deepEqual(archivedTexts, ['事实3', '事实4']);
  assert.equal(JSON.stringify(list), before, '入参不能被改');
});

test('capRecords：没超限时原样返回', () => {
  const list = [mk()];
  const out = record.capRecords(list, { cap: 30, tier: 'L' });
  assert.equal(out.demoted.length, 0);
  assert.equal(out.records[0].state, 'active');
});

test('capByKind：各 kind 各占各的额度，性格/话题不挤偏好', () => {
  const now = 1760000000000;
  const list = [];
  for (let i = 0; i < 5; i += 1) {
    list.push(mk({ kind: 'preference', text: `偏好${i}`, ts: now, confidence: 0.9 }));
    list.push(mk({ kind: 'trait', text: `性格${i}`, ts: now, confidence: 0.9 }));
    list.push(mk({ kind: 'thread', text: `话题${i}`, ts: now, confidence: 0.9 }));
  }
  const out = record.capByKind(list, { caps: { preference: 3, trait: 2, thread: 1 }, now });
  const count = (kind) => out.filter((r) => r.kind === kind && r.state === 'active').length;
  assert.equal(count('preference'), 3);
  assert.equal(count('trait'), 2);
  assert.equal(count('thread'), 1);
  assert.equal(out.length, list.length, '只降级不删除');
  assert.equal(out.filter((r) => r.state === 'archived').length, 9);
});

test('capByKind：没给上限的 kind 原样保留', () => {
  const now = 1760000000000;
  const list = [mk({ kind: 'relation', text: '同事', ts: now }), mk({ kind: 'thread', text: '话题', ts: now })];
  const out = record.capByKind(list, { caps: { preference: 0 }, now });
  assert.equal(out.find((r) => r.kind === 'relation').state, 'active');
});
