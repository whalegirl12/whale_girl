'use strict';

/**
 * 「清空指定对话记忆」必须同时清掉按人归并的 subjects/ 中长期记录，
 * 并且只清这一个会话的记录。subjects 文件混有多个会话、多个作用域的记录，
 * 整份删除会误伤其他会话；只删目录又会让同一 chatId 重现时旧记忆复活。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Store } = require('../src/memory/store');
const record = require('../src/memory/record');
const recordStore = require('../src/memory/recordStore');
const { chatHash, personHash } = require('../src/memory/hash');

const CHAT_A = 'wechat:g:reset_a@chatroom';
const CHAT_B = 'wechat:g:reset_b@chatroom';
const UID = 'wxid_shared_person';

function setup(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-memory-reset-'));
  const store = new Store({ dir: root, logger: null });
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 60 });
  });
  return { store, root, memoryDir: store.memoryDir };
}

function fact(text, over = {}) {
  return record.makeRecord({ kind: 'fact', text, subject: UID, ts: 1760000000000, ...over });
}

function writeRawSubjects(memoryDir, records) {
  const file = path.join(memoryDir, 'subjects', `${personHash(UID)}.json`);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify({ version: 1, uid: UID, records: records.filter(Boolean) }));
  return file;
}

test('清空会话 A 会删除 A 的长期记录，同 chatId 重建后不复活，B 和 subject 作用域保留', (t) => {
  const { store, memoryDir } = setup(t);
  store.ensureSession(CHAT_A, { platform: 'wechat', chatType: 'group', title: 'A' });
  store.ensureSession(CHAT_B, { platform: 'wechat', chatType: 'group', title: 'B' });
  store.appendMessage(CHAT_A, { role: 'user', uid: UID, name: '小海', text: '我在 A 说过的话' });
  store.appendMessage(CHAT_B, { role: 'user', uid: UID, name: '小海', text: '我在 B 说过的话' });

  const aText = 'A 会话专属事实';
  const bText = 'B 会话专属事实';
  const subjectText = '跨会话的本人属性';
  const legacyScopeText = '没有 scope 但来源是 A 的旧记录';
  const rawOnlyA = JSON.parse(JSON.stringify(fact(aText, {
    scope: `chat:${chatHash(CHAT_A)}`,
    source: { chatId: CHAT_A, messageIds: ['a1'] },
  })));
  delete rawOnlyA.scope;
  rawOnlyA.text = legacyScopeText;
  const file = writeRawSubjects(memoryDir, [
    fact(aText, {
      scope: `chat:${chatHash(CHAT_A)}`,
      source: { chatId: CHAT_A, messageIds: ['a1'] },
    }),
    fact(bText, {
      scope: `chat:${chatHash(CHAT_B)}`,
      source: { chatId: CHAT_B, messageIds: ['b1'] },
    }),
    fact(subjectText, { kind: 'trait', scope: `subject:${UID}` }),
    rawOnlyA,
  ]);
  // 坏文件认不出归属，必须原样保留，不能为了清空 A 把别人的档案一并丢掉。
  const broken = path.join(memoryDir, 'subjects', 'ffffffffffffffff.json');
  fs.writeFileSync(broken, '{not json');

  assert.equal(store.resetSession(CHAT_A), true);
  assert.equal(fs.existsSync(path.join(memoryDir, 'chats', chatHash(CHAT_A))), false);
  assert.equal(fs.existsSync(path.join(memoryDir, 'chats', chatHash(CHAT_B))), true);
  assert.equal(fs.existsSync(broken), true);

  const after = recordStore.readSubjects(memoryDir, UID);
  assert.deepEqual(after.map((item) => item.text).sort(), [bText, subjectText].sort());
  assert.ok(!JSON.stringify(JSON.parse(fs.readFileSync(file, 'utf8'))).includes(aText));
  assert.ok(!JSON.stringify(JSON.parse(fs.readFileSync(file, 'utf8'))).includes(legacyScopeText));
  assert.equal(after.some((item) => item.text === bText), true);

  // 同一个 chatId 重新出现时，旧长期事实不能随之恢复。
  store.ensureSession(CHAT_A, { platform: 'wechat', chatType: 'group', title: '全新 A' });
  const chatA = store.chatStore.chats.get(CHAT_A);
  const view = store._viewCard(chatA, UID);
  assert.ok(!JSON.stringify(view).includes(aText));
  assert.ok(!JSON.stringify(view).includes(legacyScopeText));

  const second = store.resetSession(CHAT_B);
  assert.equal(second, true);
  const remaining = recordStore.readSubjects(memoryDir, UID);
  assert.deepEqual(remaining.map((item) => item.text), [subjectText]);
  assert.equal(fs.existsSync(path.join(memoryDir, 'chats', chatHash(CHAT_B))), false);
  assert.equal(fs.existsSync(path.join(memoryDir, 'chats', chatHash(CHAT_A))), true);
});

test('某人只在一个会话留下长期记录时删掉该人的 subject 文件', (t) => {
  const { store, memoryDir } = setup(t);
  store.ensureSession(CHAT_A, { platform: 'wechat', chatType: 'group', title: 'A' });
  const file = writeRawSubjects(memoryDir, [
    fact('只属于 A 的事实', { scope: `chat:${chatHash(CHAT_A)}` }),
  ]);
  assert.equal(fs.existsSync(file), true);
  assert.equal(store.resetSession(CHAT_A), true);
  assert.equal(fs.existsSync(file), false);
  assert.deepEqual(recordStore.readSubjects(memoryDir, UID), []);
});

test('已归档会话也能清空磁盘归档和 subjects，其他会话不受影响', (t) => {
  const { store, memoryDir } = setup(t);
  store.ensureSession(CHAT_A, { platform: 'wechat', chatType: 'group', title: 'A' });
  store.ensureSession(CHAT_B, { platform: 'wechat', chatType: 'group', title: 'B' });
  const archived = store.chatStore.archiveIdle(Date.now() + 365 * 86400000);
  assert.ok(archived.includes(CHAT_A));
  assert.equal(archived.includes(CHAT_B), true);
  store.ensureSession(CHAT_B, { platform: 'wechat', chatType: 'group', title: 'B' });
  writeRawSubjects(memoryDir, [
    fact('归档 A 的事实', { scope: `chat:${chatHash(CHAT_A)}` }),
    fact('仍在 B 的事实', { scope: `chat:${chatHash(CHAT_B)}` }),
  ]);
  const archiveA = path.join(memoryDir, 'archive', chatHash(CHAT_A));
  const archiveB = path.join(memoryDir, 'archive', chatHash(CHAT_B));
  assert.equal(fs.existsSync(archiveA), true);
  assert.equal(store.resetSession(CHAT_A), true);
  assert.equal(fs.existsSync(archiveA), false);
  assert.equal(fs.existsSync(archiveB), true);
  assert.deepEqual(recordStore.readSubjects(memoryDir, UID).map((item) => item.text), ['仍在 B 的事实']);
});

test('resetAll 清空所有 subjects 和 archive，并让旧 chat 对象无法回写长期记录', (t) => {
  const { store, memoryDir } = setup(t);
  store.ensureSession(CHAT_A, { platform: 'wechat', chatType: 'group', title: 'A' });
  const oldChat = store.chatStore.chats.get(CHAT_A);
  writeRawSubjects(memoryDir, [
    fact('A 的旧事实', { scope: `chat:${chatHash(CHAT_A)}` }),
    fact('B 的旧事实', { scope: `chat:${chatHash(CHAT_B)}` }),
    fact('subject 旧属性', { scope: `subject:${UID}` }),
  ]);
  fs.mkdirSync(path.join(memoryDir, 'archive', chatHash(CHAT_B)), { recursive: true });
  store.resetAll();
  assert.equal(fs.existsSync(path.join(memoryDir, 'subjects')), false);
  assert.equal(fs.existsSync(path.join(memoryDir, 'archive')), false);
  assert.equal(oldChat.deleted, true);
  assert.deepEqual(recordStore.readSubjects(memoryDir, UID), []);

  // 被清空前启动的后台任务还持有旧 chat；它们不能在清理后把旧会话的长期记录写回来。
  store._writeFacts(oldChat, UID, [{ kind: 'preference', key: 'food', text: '旧事实不该复活' }], { id: 'm9', ts: Date.now() });
  oldChat.meta.state = oldChat.meta.state || {};
  store._saveSubjectRecords(oldChat, UID, () => [
    record.makeRecord({ kind: 'fact', text: '旧延迟写入也不该复活', scope: `chat:${chatHash(CHAT_A)}` }),
  ]);
  assert.deepEqual(recordStore.readSubjects(memoryDir, UID), []);
  assert.equal(fs.existsSync(path.join(memoryDir, 'chats', chatHash(CHAT_A))), false);
});
