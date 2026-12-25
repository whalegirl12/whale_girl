'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { performance } = require('node:perf_hooks');
const { rank, vectorize } = require('../src/core/stickerVectors');
const descriptions = require('../src/adapters/stickerDescriptions.json');
const manifest = require('../assets/stickers/manifest.json');

const fileByHash = new Map(manifest.files.map(row => [row.sha256, row.file]));
const rows = Object.entries(descriptions).map(([hash, metadata]) => {
  assert.ok(fileByHash.has(hash), '官方语义必须对应清单中的真实图片');
  const file = fileByHash.get(hash);
  const label = file.split('/')[0];
  return {
    id: file,
    name: file.split('/').pop(),
    label,
    emotion: label,
    hash,
    metadata,
    vector: vectorize(metadata),
  };
});

test('真实 43 张官方图覆盖四分类，指定动作与安慰场景可区分', () => {
  assert.equal(manifest.files.length, 43);
  assert.equal(rows.length, 43);
  assert.deepEqual([...new Set(rows.map(row => row.label))].sort(),
    ['大肥鱼', '开心', '傲娇', '炸毛'].sort());

  const salute = rank(rows, '大肥鱼敬礼');
  assert.ok(salute[0]?.hash.startsWith('162bbca3'));
  assert.match(salute[0].reasons.join(' '), /敬礼/);

  for (const query of ['我需要安慰', '我已经很难过了', '刚失恋很难过', '我想要一个拥抱']) {
    const hits = rank(rows, query);
    assert.ok(hits[0]?.hash.startsWith('dc83bf34'), query + ' 命中了 ' + hits[0]?.metadata.summary);
    assert.ok(hits.length <= 3);
  }
});

test('严肃道歉和 metadata.avoidWhen 能压住玩闹、庆祝与镜像负面情绪', () => {
  assert.deepEqual(rank(rows, '严肃道歉'), []);
  assert.deepEqual(rank(rows, '对方正在难过，不要打趣'), []);
  assert.deepEqual(rank(rows, '这是严肃道歉，别发庆祝表情'), []);
  assert.deepEqual(rank(rows, '傲娇，真实冲突，认真道歉'), []);
  assert.equal(rank(rows, '笨蛋，认真道歉').some(hit => hit.hash.startsWith('222d033a')), false);
});

test('一万张已建向量的图库仍能在一轮内完成检索', () => {
  const tenThousand = Array.from({ length: 10_000 }, (_, index) => {
    const base = rows[index % rows.length];
    return {
      ...base,
      id: base.id + '?fixture=' + index,
      hash: index.toString(16).padStart(64, '0'),
    };
  });
  const started = performance.now();
  const hits = rank(tenThousand, '我需要安慰');
  const elapsed = performance.now() - started;
  assert.ok(hits.length >= 1 && hits.length <= 3);
  assert.ok(elapsed < 1_500, '一万张检索耗时 ' + elapsed.toFixed(1) + 'ms');
});

test('明确角色、动作、配字和避免场景约束全部候选', () => {
  assert.deepEqual(rank(rows, '大肥鱼挥拳鼓励我'), []);
  const sample = {
    ...rows[0], label: '测试角色',
    metadata: { ...rows[0].metadata, summary: '挥拳', action: ['挥拳'], visibleText: ['GO GO'], keywords: ['加油'] },
  };
  sample.vector = vectorize(sample.metadata);
  assert.deepEqual(rank([...rows, sample], '发一张写着GO GO的表情包').map(i => i.id), [sample.id]);
  assert.deepEqual(rank([...rows, sample], '大肥鱼挥拳'), []);
  assert.equal(rank([sample], '挥拳')[0]?.id, sample.id);
  assert.deepEqual(rank(rows, '对方正在悲伤，大肥鱼挥拳'), []);
  for (const text of ['我需要安慰', '不开心', '我已经很难过了']) {
    const hits = rank(rows, text);
    assert.ok(hits.length > 0);
    assert.ok(hits.every(i => !/求安慰|庆祝|祝贺/.test(i.metadata.intent.join(' '))));
  }
  assert.ok(rank(rows, '发个表情包').length > 0);
  assert.deepEqual(rank(rows, '发个表情包', { strict: true }), []);
});


test('明确索要内置表情时，试试、试试看和看看不应使候选消失', () => {
  for (const text of ['发个表情包试试', '给我发个表情包试试', '发个表情包试试看', '来张表情包看看']) {
    const hits = rank(rows, text);
    assert.ok(hits.length > 0, text);
    assert.ok(hits.every(item => item.metadata.source !== 'pending'));
    assert.deepEqual(rank(rows, text, { strict: true }), [], '严格模式仍须主题匹配');
  }
  for (const text of ['不要发个表情包试试', '发个嘲笑他的表情包试试']) {
    assert.deepEqual(rank(rows, text), []);
  }
});
