'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { replaceFileAtomicSync } = require('../infra/atomicFile');
const { buildIndex, search } = require('./search');
const { tokens } = require('./retrieval');
const { isVerifiedOwner } = require('../core/master');
const LIMITS = { entries: 2000, text: 2000, document: 500000, chunks: 1000 };
function fail(message) { throw new Error(message); }
function relevantExcerpt(text, query, max = 800) {
  const value = String(text || '');
  if (value.length <= max) return value;
  const terms = [String(query || '').trim(), ...tokens(query).sort((a, b) => b.length - a.length)]
    .filter((term, i, all) => term && all.indexOf(term) === i);
  let hit = -1;
  let width = 0;
  for (const term of terms) {
    const at = value.toLowerCase().indexOf(term.toLowerCase());
    if (at >= 0 && (hit < 0 || term.length > width)) { hit = at; width = term.length; }
  }
  if (hit < 0) return value.slice(0, max) + '…';
  const room = max - 2;
  const start = Math.max(0, Math.min(value.length - room, hit - Math.floor((room - width) / 2)));
  return (start ? '…' : '') + value.slice(start, start + room) + (start + room < value.length ? '…' : '');
}
function context(config, msg) {
  const platform = msg.platform || 'wechat';
  const uid = String(msg.senderId || '').trim();
  const chat = String(msg.chatId || '').trim();
  if (!uid || !chat || !['wechat', 'web'].includes(platform)) fail('knowledge_identity_required');
  return { owner: isVerifiedOwner(config, msg), person: JSON.stringify([platform, uid]),
    group: msg.chatType === 'group' ? JSON.stringify([platform, chat]) : '' };
}
class KnowledgeStore {
  constructor(dataDir) { this.file = path.join(dataDir, 'knowledge', 'store.json'); }
  load() {
    let raw;
    try { raw = fs.readFileSync(this.file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return []; throw e; }
    const data = JSON.parse(raw);
    if (data.version !== 1 || !Array.isArray(data.entries) || data.entries.length > LIMITS.entries ||
      data.entries.some(e => !e || !['global', 'person', 'group'].includes(e.scope) || typeof e.key !== 'string' || typeof e.id !== 'string' || typeof e.text !== 'string')) fail('knowledge_invalid_store');
    return data.entries;
  }
  save(entries) {
    fs.mkdirSync(path.dirname(this.file), { recursive: true });
    replaceFileAtomicSync(this.file, JSON.stringify({ version: 1, entries }, null, 2));
  }
  visible(e, ctx) { return ctx.admin === true || e.scope === 'global' || e.scope === 'person' && e.key === ctx.person || e.scope === 'group' && Boolean(ctx.group) && e.key === ctx.group; }
  list(ctx) { return this.load().filter(e => this.visible(e, ctx)); }
  target(ctx, scope, key) {
    if (!['global', 'person', 'group'].includes(scope)) fail('knowledge_invalid_scope');
    if (ctx.admin) {
      if (scope === 'global') return '';
      let parts; try { parts = JSON.parse(key); } catch { fail('knowledge_invalid_key'); }
      if (!Array.isArray(parts) || parts.length !== 2 || !['wechat', 'web'].includes(parts[0]) || typeof parts[1] !== 'string' || !parts[1].trim()) fail('knowledge_invalid_key');
      return JSON.stringify(parts);
    }
    if (scope !== 'person' && !ctx.owner) fail('knowledge_owner_required');
    const out = scope === 'global' ? '' : ctx[scope];
    if (scope !== 'global' && !out) fail('knowledge_scope_unavailable');
    return out;
  }
  put(ctx, { id, scope = 'person', key, text, source, title }) {
    const target = this.target(ctx, scope, key);
    if (typeof text !== 'string' || !text.trim() || text.length > LIMITS.text) fail('knowledge_invalid_text');
    const entries = this.load();
    const old = id ? entries.find(e => e.id === id) : null;
    if (id && !old) fail('knowledge_not_found');
    if (old && (old.scope !== scope || old.key !== target)) fail('knowledge_scope_mismatch');
    if (!old && entries.length >= LIMITS.entries) fail('knowledge_full');
    const entry = { ...(old?.documentId ? { documentId: old.documentId } : {}), id: old?.id || randomUUID(), scope, key: target, text: text.trim(), source: String(source ?? old?.source ?? 'teaching').slice(0, 120),
      title: String(title ?? old?.title ?? '').slice(0, 120), createdAt: old?.createdAt || new Date().toISOString(), updatedAt: new Date().toISOString() };
    if (old) entries[entries.indexOf(old)] = entry; else entries.push(entry);
    this.save(entries); return entry;
  }
  remove(ctx, id) {
    const entries = this.load(); const entry = entries.find(e => e.id === id);
    if (!entry) fail('knowledge_not_found');
    this.target(ctx, entry.scope, entry.key);
    if (!ctx.admin && !this.visible(entry, ctx)) fail('knowledge_forbidden');
    this.save(entries.filter(e => e.id !== id)); return true;
  }
  importDocument(ctx, { scope = 'global', key, name, text }) {
    const target = this.target(ctx, scope, key);
    if (!ctx.admin && !ctx.owner) fail('knowledge_owner_required');
    if (typeof name !== 'string' || !/\.(txt|md)$/i.test(name) || typeof text !== 'string' || !text.trim() || text.length > LIMITS.document) fail('knowledge_invalid_document');
    const chunks = [];
    for (let i = 0; i < text.length; i += 700) chunks.push(text.slice(i, i + 800));
    if (chunks.length > LIMITS.chunks) fail('knowledge_document_too_large');
    const entries = this.load();
    if (entries.length + chunks.length > LIMITS.entries) fail('knowledge_full');
    const documentId = randomUUID(); const now = new Date().toISOString();
    entries.push(...chunks.map((text, i) => ({ id: randomUUID(), documentId, scope, key: target, text,
      source: name.slice(0, 120), title: name.slice(0, 100) + ' #' + (i + 1), createdAt: now, updatedAt: now })));
    this.save(entries); return { documentId, chunks: chunks.length };
  }
  query(ctx, query, limit = 5) {
    if (typeof query !== 'string' || !query.trim() || query.length > 500) fail('knowledge_invalid_query');
    return search(buildIndex(this.list(ctx)), query, { topK: Math.max(1, Math.min(10, Number(limit) || 5)) })
      .map(({ chunk, score }) => ({ ...chunk, text: relevantExcerpt(chunk.text, query), score }));
  }
}
function store(config) { return new KnowledgeStore(config.paths.dataDir); }
function recall(config, msg, query) { return store(config).query(context(config, msg), query); }
function command(config, msg, input) {
  const match = /^(记住|全局记住|本群记住|修改知识|忘掉知识)[：:]\s*([\s\S]+)$/.exec(String(input).trim());
  if (!match) return null;
  const ctx = context(config, msg); const kb = store(config);
  if (match[1] === '忘掉知识') { kb.remove(ctx, match[2].trim()); return '已删除这条知识。'; }
  if (match[1] === '修改知识') {
    const parts = /^(\S+)\s+([\s\S]+)$/.exec(match[2]);
    if (!parts) fail('knowledge_update_requires_id_and_text');
    const old = kb.list(ctx).find(e => e.id === parts[1]);
    if (!old) fail('knowledge_not_found');
    kb.put(ctx, { ...old, text: parts[2] }); return '已更新这条知识。';
  }
  const scope = match[1] === '全局记住' ? 'global' : match[1] === '本群记住' ? 'group' : 'person';
  const entry = kb.put(ctx, { scope, text: match[2] });
  return '已记入' + ({ global: '全局', group: '本群', person: '你的个人' })[scope] + '知识。编号 ' + entry.id;
}
module.exports = { KnowledgeStore, context, store, recall, command, LIMITS };
