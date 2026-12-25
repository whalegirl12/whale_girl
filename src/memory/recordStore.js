'use strict';

/**
 * 记录的文件层：中期时间线（timeline.jsonl）+ 长期主体档案（subjects/<uid>.json）。
 *
 * 为什么分成两个文件：
 *   - timeline 是**只追加**的事件流（摘要 / 事件 / 关系），按 chat 隔离，读的时候
 *     从后往前取最近若干段；
 *   - subjects 是**按人归并**的长期事实，跨会话可用，必须整份重写（要排序、要压容量）。
 * 强塞进一个文件会逼出「读全量再过滤」，一个群几千段就把启动拖死。
 *
 * 这一层只做 I/O 和校验，不决定任何业务规则（提升/降级在 record.js）。
 */

const fs = require('node:fs');
const path = require('node:path');
const record = require('./record');
const { personHash, chatHash } = require('./hash');

const TIMELINE_FILE = 'timeline.jsonl';
const SUBJECT_DIR = 'subjects';
const SUBJECT_FILE_RE = /^[0-9a-f]{16}\.json$/;

function timelinePath(chatDir) {
  return path.join(chatDir, TIMELINE_FILE);
}

function subjectPath(memoryDir, uid) {
  const safe = String(uid || '').trim();
  if (!safe) throw new TypeError('subject uid 不能为空');
  return path.join(memoryDir, SUBJECT_DIR, `${personHash(safe)}.json`);
}

/** 读时间线；坏行跳过（崩溃时最后一行可能只写了一半），不因为一条脏数据丢掉整段历史 */
function readTimeline(chatDir) {
  let text = '';
  try {
    text = fs.readFileSync(timelinePath(chatDir), 'utf8');
  } catch {
    return [];
  }
  const out = [];
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    try {
      const item = record.normalizeRecord(JSON.parse(trimmed));
      if (item) out.push(item);
    } catch { /* 坏行跳过 */ }
  }
  return out;
}

/**
 * 追加记录。返回真正写下去的条数。
 * 每条必须是合法 Record（normalize 后仍存在），空文本直接跳过。
 */
function appendTimeline(chatDir, records) {
  const incoming = (Array.isArray(records) ? records : [records])
    .map((item) => record.normalizeRecord(item))
    .filter(Boolean);
  // 同 id 已存在就跳过：崩溃后重试同一个 episode 不能把同一条事件写两遍
  const existing = new Set(readTimeline(chatDir).map((item) => item.id));
  const list = incoming.filter((item) => !existing.has(item.id));
  if (!list.length) return 0;
  fs.mkdirSync(chatDir, { recursive: true });
  const body = list.map((item) => JSON.stringify(item)).join('\n') + '\n';
  const fd = fs.openSync(timelinePath(chatDir), 'a');
  try {
    fs.writeSync(fd, body);
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  return list.length;
}

function readSubjects(memoryDir, uid) {
  let raw = null;
  try {
    raw = JSON.parse(fs.readFileSync(subjectPath(memoryDir, uid), 'utf8'));
  } catch {
    return [];
  }
  const list = Array.isArray(raw) ? raw : (raw && Array.isArray(raw.records) ? raw.records : []);
  return list.map((item) => record.normalizeRecord(item)).filter(Boolean);
}

/** 原子写：先写 .tmp 再 rename，进程被 kill 也不会留下半份档案 */
function writeSubjects(memoryDir, uid, records) {
  const list = (Array.isArray(records) ? records : [])
    .map((item) => record.normalizeRecord(item))
    .filter(Boolean);
  const file = subjectPath(memoryDir, uid);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify({ version: 1, uid: String(uid), records: list }, null, 2));
  fs.renameSync(tmp, file);
  return list.length;
}

/** 整份重写 timeline（清理 / 合并时用；正常写入仍然只追加） */
function writeTimeline(chatDir, records) {
  const list = (Array.isArray(records) ? records : []).map((item) => record.normalizeRecord(item)).filter(Boolean);
  fs.mkdirSync(chatDir, { recursive: true });
  const file = timelinePath(chatDir);
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, list.map((item) => JSON.stringify(item)).join('\n') + (list.length ? '\n' : ''));
  fs.renameSync(tmp, file);
  return list.length;
}

/** 先写同目录临时文件再 rename，失败时清掉临时文件，不留半份档案 */
function writeJsonAtomic(file, value) {
  const tmp = `${file}.${process.pid}.${Date.now()}.tmp`;
  try {
    fs.writeFileSync(tmp, JSON.stringify(value, null, 2), 'utf8');
    fs.renameSync(tmp, file);
  } catch (err) {
    try { fs.unlinkSync(tmp); } catch { /* 临时文件可能根本没写出来 */ }
    throw err;
  }
}

/**
 * 一条 subjects 记录是否属于指定会话。
 *
 * subjects 文件按人归并、混有多个会话的记录，所以不能整份删，只能按归属精确筛：
 *   - scope 是 `chat:<本会话 hash>`：属于本会话；
 *   - scope 是别的会话 / `subject:`：属于别人，绝不动；
 *   - scope 缺失或不合法：makeRecord 读盘时会按 source.chatId 推导归属，
 *     所以来源会话散列等于本会话的记录也属于本会话。
 */
function recordBelongsToChat(item, { chatId = '', chatHash: targetHash = '' } = {}) {
  if (!item || typeof item !== 'object' || Array.isArray(item)) return false;
  const hash = String(targetHash || '');
  if (!/^[0-9a-f]{16}$/.test(hash)) return false;
  const targetScope = `chat:${hash}`;
  const scope = record.normalizeScope(item.scope);
  if (scope === targetScope) return true;
  if (scope) return false;
  const source = item.source && typeof item.source === 'object' ? item.source : null;
  const sourceChatId = source ? String(source.chatId || '') : '';
  if (!sourceChatId) return false;
  if (chatId && sourceChatId === String(chatId)) return true;
  return chatHash(sourceChatId) === hash;
}

/**
 * 清空某个会话散落在 subjects/ 里的长期记录。
 *
 * 逐个文件读原始 JSON，只移除属于该会话的记录；仍含其他会话记录的文件原子重写，
 * 一条不剩的文件直接删除。坏文件认不出归属，保持不动，不能为了清理一个会话把别人的档案赔进去。
 * 返回 { files, removed }：被重写/删除的文件数、移除的记录数。
 */
function purgeChatRecords(memoryDir, { chatId = '', chatHash: targetHash = '' } = {}) {
  const hash = String(targetHash || '');
  if (!/^[0-9a-f]{16}$/.test(hash)) return { files: 0, removed: 0 };
  const dir = path.join(memoryDir, SUBJECT_DIR);
  let names = [];
  try {
    names = fs.readdirSync(dir);
  } catch (err) {
    if (err && err.code === 'ENOENT') return { files: 0, removed: 0 };
    throw err;
  }
  let files = 0;
  let removed = 0;
  for (const name of names) {
    if (!SUBJECT_FILE_RE.test(name)) continue;
    const file = path.join(dir, name);
    let raw;
    try {
      raw = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch {
      continue;
    }
    const isArray = Array.isArray(raw);
    const list = isArray ? raw : (raw && Array.isArray(raw.records) ? raw.records : null);
    if (!list) continue;
    const kept = list.filter((item) => !recordBelongsToChat(item, { chatId, chatHash: hash }));
    const count = list.length - kept.length;
    if (!count) continue;
    files += 1;
    removed += count;
    if (!kept.length) {
      fs.unlinkSync(file);
      continue;
    }
    writeJsonAtomic(file, isArray ? kept : { ...raw, records: kept });
  }
  return { files, removed };
}

/** 清空所有长期记录（重置全部记忆时用）；只删 subjects/，不碰 legacy/ */
function clearAllSubjects(memoryDir) {
  const dir = path.join(memoryDir, SUBJECT_DIR);
  const existed = fs.existsSync(dir);
  fs.rmSync(dir, { recursive: true, force: true, maxRetries: 3, retryDelay: 40 });
  return existed;
}


module.exports = {
  TIMELINE_FILE,
  SUBJECT_DIR,
  timelinePath,
  subjectPath,
  readTimeline,
  appendTimeline,
  writeTimeline,
  readSubjects,
  writeSubjects,
  recordBelongsToChat,
  purgeChatRecords,
  clearAllSubjects,
};



