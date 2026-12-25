'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Readable } = require('node:stream');
const register = require('../src/http/routes/knowledge');
const { buildBlocks } = require('../src/persona/prompt');
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'knowledge-http-'));
const routes = new Map();
register({ get: (p, f) => routes.set(p, f), post: (p, f) => routes.set(p, f) });
async function call(url, body = {}, remoteAddress = '127.0.0.1') {
  const req = Readable.from([Buffer.from(JSON.stringify(body))]);
  req.socket = { remoteAddress };
  let status; let data;
  const res = { writeHead: code => { status = code; }, end: raw => { data = JSON.parse(raw); } };
  await routes.get(url)({ config: { paths: { dataDir: dir } } }, req, res);
  return { status, data };
}
(async () => {
 try {
  assert.equal((await call('/api/knowledge', {}, '192.0.2.1')).status, 403);
  const saved = await call('/api/knowledge/save', { scope: 'global', text: '售后知识内容' });
  assert.equal(saved.status, 200);
  const read = await call('/api/knowledge');
  assert.equal(read.data.entries[0].text, '售后知识内容');
  assert.equal((await call('/api/knowledge/import', { scope: 'global', name: 'a.md', text: '售后知识文档' })).status, 200);
  assert.equal((await call('/api/knowledge/delete', { id: saved.data.entry.id })).status, 200);
  assert.equal((await call('/api/knowledge/delete', { id: 'missing' })).status, 400);
  const blocks = buildBlocks({ config: { persona: {}, group: {}, memory: {}, reply: {} }, msg: { knowledge: [{ text: '售后知识内容', scope: 'global', source: 'guide', updatedAt: '2026-01-01' }] } });
  assert(blocks.dynamic.some(s => s.includes('售后知识内容') && s.includes('guide')));
  console.log('knowledge HTTP and prompt injection integration passed');
 } finally { fs.rmSync(dir, { recursive: true, force: true }); }
})().catch(e => { console.error(e); process.exitCode = 1; });

