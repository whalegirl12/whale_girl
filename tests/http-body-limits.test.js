'use strict';

/**
 * KCOMM-P2-01 契约回归：HTTP 请求体上限与 413 语义。
 *
 * 契约（docs/统一调度规范.md「HTTP 请求体上限契约」）：
 *   - 默认上限 MAX_BODY = 2 MiB（按 UTF-8 字节计）；恰好等于上限可读，超 1 字节即 413；
 *   - 超限后继续把请求体读完丢弃，客户端一定能收到 JSON 413 而不是连接重置；
 *   - 需要更大请求体的路由必须显式引用 BODY_LIMITS 里的登记项；
 *   - 路由自己的业务 catch 不得把 413 改写成 400 或静默忽略。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { PassThrough, Readable } = require('node:stream');

const { readBody, MAX_BODY, BODY_LIMITS } = require('../src/http/protocol');
const { Router } = require('../src/http/router');
const vision = require('../src/adapters/vision');
const { LIMITS: KNOWLEDGE_LIMITS } = require('../src/memory/knowledge');

const jsonBodyOfSize = (bytes) => {
  assert.ok(bytes >= 8);
  const text = '{"x":"' + 'a'.repeat(bytes - 8) + '"}';
  assert.equal(Buffer.byteLength(text), bytes);
  return text;
};

function loopbackReq(method, url, body) {
  const req = new PassThrough();
  if (body !== undefined) req.end(body); else req.end();
  Object.assign(req, {
    method, url,
    socket: { remoteAddress: '127.0.0.1' },
    headers: { host: 'localhost', 'content-type': 'application/json' },
  });
  return req;
}

function collectingRes() {
  return {
    headers: {},
    setHeader(key, value) { this.headers[String(key).toLowerCase()] = value; },
    writeHead(status) { this.status = status; },
    end(raw) {
      this.raw = raw;
      try { this.body = JSON.parse(raw); } catch { this.body = raw; }
    },
  };
}

test('默认上限就是 2 MiB，且恰好等于上限的 JSON 能正常读取', async () => {
  assert.equal(MAX_BODY, 2 * 1024 * 1024);
  const req = new PassThrough();
  const pending = readBody(req);
  const body = jsonBodyOfSize(MAX_BODY);
  // 分两片写，覆盖跨 chunk 累加计数的路径。
  req.write(body.slice(0, 1024 * 1024));
  req.end(body.slice(1024 * 1024));
  const parsed = await pending;
  assert.equal(parsed.x.length, MAX_BODY - 8);
});

test('超上限立即 413，并继续消费完剩余请求体（不 destroy 连接）', async () => {
  const req = new PassThrough();
  let ended = false;
  const endSeen = new Promise(resolve => req.once('end', () => { ended = true; resolve(); }));
  const pending = readBody(req);
  const body = jsonBodyOfSize(3 * 1024 * 1024);
  const cut = MAX_BODY + 10; // 第一片就已越界，但整份请求体还剩约 1 MiB 没送
  req.write(body.slice(0, cut));
  await assert.rejects(pending, (err) => {
    assert.equal(err.statusCode, 413);
    assert.equal(err.message, '请求体太大');
    return true;
  });
  assert.equal(ended, false, '拒绝时请求体还没读完，必须继续挂着监听');
  assert.equal(req.destroyed, false, 'readBody 不得在超限时 destroy 请求流');
  req.write(body.slice(cut));
  req.end();
  await endSeen;
  assert.equal(ended, true);
});

test('自定义小上限按 UTF-8 字节计算：等于上限通过，多 1 字节 413', async () => {
  const limit = 64;
  const body = JSON.stringify({ t: '鲸'.repeat(Math.floor((limit - 8) / 3)) });
  assert.ok(Buffer.byteLength(body) <= limit, '多字节字符按 UTF-8 字节计入，不按字符数');
  const req = new PassThrough();
  const pending = readBody(req, limit);
  req.end(body);
  const out = await pending;
  assert.equal(out.t, '鲸'.repeat(Math.floor((limit - 8) / 3)));

  const over = JSON.stringify({ t: '鲸'.repeat(Math.floor((limit - 8) / 3) + 2) });
  assert.ok(Buffer.byteLength(over) > limit);
  const req2 = new PassThrough();
  const pending2 = readBody(req2, limit);
  req2.end(over);
  await assert.rejects(pending2, { statusCode: 413 });
});

test('Router 把 readBody 的 413 统一写成 JSON 413，路由业务 catch 不得改写', async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-body-limit-'));
  try {
    const logger = { info() {}, warn() {}, error() {} };
    const runtime = { config: { paths: { dataDir: root } }, logger };
    const router = new Router(runtime);
    require('../src/http/routes/knowledge')(router);
    const res = collectingRes();
    const pending = router.handle(loopbackReq('POST', '/api/knowledge/import', jsonBodyOfSize(MAX_BODY + 1)), res);
    await pending;
    assert.equal(res.status, 413, '知识库导入超限必须回 413，而不是被业务 catch 折成 400');
    assert.equal(res.body.ok, false);
    assert.equal(res.body.error, '请求体太大');
  } finally {
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  }
});

test('/api/vision/test 不再吞掉 413（小请求体可容错，超限必须回 413 且不调用视觉服务）', async (t) => {
  let calls = 0;
  const original = vision.describe;
  vision.describe = async () => { calls += 1; return 'should-not-run'; };
  t.after(() => { vision.describe = original; });
  const logger = { info() {}, warn() {}, error() {} };
  const router = new Router({ config: {}, logger });
  require('../src/http/routes/vision')(router);
  router.post('/api/echo', async (runtime, req, res) => {
    const { json } = require('../src/http/protocol');
    return json(res, 200, await readBody(req));
  });
  const res = collectingRes();
  await router.handle(loopbackReq('POST', '/api/vision/test', jsonBodyOfSize(MAX_BODY + 1)), res);
  assert.equal(res.status, 413);
  assert.equal(res.body.error, '请求体太大');
  assert.equal(calls, 0, '超限请求体不得进入视觉服务');
});

test('各路由显式覆盖的上限登记在 BODY_LIMITS，并与业务上限对得上', () => {
  assert.equal(BODY_LIMITS.settingsProbe, 4 * 1024 * 1024);
  assert.equal(BODY_LIMITS.visionImage, 12 * 1024 * 1024);
  assert.equal(BODY_LIMITS.stickerSemantic, 64 * 1024);
  assert.equal(BODY_LIMITS.stickerPackSmall, 256 * 1024);
  assert.equal(BODY_LIMITS.stickerPackLarge, 22 * 1024 * 1024);
  // 表情包 ZIP 上限 16 MiB：Base64 包成 JSON 后必须装得进 packLarge。
  const zip16 = Buffer.alloc(16 * 1024 * 1024).toString('base64');
  assert.ok(Buffer.byteLength(JSON.stringify({ data: zip16 })) <= BODY_LIMITS.stickerPackLarge,
    '16 MiB ZIP 的 Base64 JSON 必须不超过 22 MiB 的 packLarge 上限');
  // 知识库导入合法正文上限（500000 字符）最坏 JSON 转义后必须装得进默认 2 MiB。
  const worst = JSON.stringify({ scope: 'global', key: 'fixture', name: 'a.md', text: '"'.repeat(KNOWLEDGE_LIMITS.document) });
  assert.ok(Buffer.byteLength(worst) <= MAX_BODY,
    '知识库文档合法上限 500000 字符在 JSON 转义后仍应小于 2 MiB 默认请求体上限');
  // 路由源码确实引用了登记项，防止有人改回散落魔法数后契约测试静默失效。
  const read = rel => fs.readFileSync(path.join(__dirname, '..', rel), 'utf8');
  for (const [file, token] of [
    ['src/http/routes/settings.js', 'BODY_LIMITS.settingsProbe'],
    ['src/http/routes/vision.js', 'BODY_LIMITS.visionImage'],
    ['src/http/routes/stickers.js', 'BODY_LIMITS.stickerSemantic'],
    ['src/http/routes/stickers.js', 'BODY_LIMITS.stickerPackLarge'],
    ['src/http/routes/stickers.js', 'BODY_LIMITS.stickerPackSmall'],
  ]) {
    assert.ok(read(file).includes(token), file + ' 必须使用 ' + token);
  }
});
