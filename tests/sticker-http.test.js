'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { PassThrough } = require('node:stream');
const { createHash } = require('node:crypto');
const { Router } = require('../src/http/router');
const register = require('../src/http/routes/stickers');
const { StickerService } = require('../src/services/stickerService');
const { forConfig } = require('../src/adapters/stickerIndex');
const vision = require('../src/adapters/vision');

const gif = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const target = { emotion: 'happy', name: '开心/示例.gif', hash: digest(gif) };
const annotation = { meaning: '击掌庆祝', keywords: ['击掌', '庆祝'], useWhen: ['击掌庆祝'] };
const endpoints = ['meaning', 'recognize', 'match', 'rescan'];

// 用真实路由和安全中间件，但不监听端口。分开发请求头和正文，能精确模拟中途切换开关。
function fixture(t, enabled = true) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-sticker-http-'));
  const dataDir = path.join(root, 'data');
  const config = {
    root, env: {}, paths: { dataDir }, features: { stickers: enabled },
    sticker: { dir: 'data/stickers', mode: 'smart' },
    server: { allowRemote: true }, gateway: { wechat: { inboundToken: 'fixture-only' } },
  };
  const file = path.join(dataDir, 'stickers', target.name);
  if (enabled) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, gif);
  }
  const service = new StickerService(config);
  const logger = { info() {}, warn() {}, error() {} };
  const router = new Router({ config, stickerService: service, logger });
  register(router);
  const original = { status: vision.status, describe: vision.describe };
  const calls = [];
  vision.status = () => ({ configured: true, supported: true });
  vision.describe = async (cfg, input) => {
    calls.push(input);
    return JSON.stringify({ ...annotation, source: 'official', enabled: false });
  };
  t.after(() => {
    Object.assign(vision, original);
    service.stop();
    fs.rmSync(root, { force: true, recursive: true, maxRetries: 5, retryDelay: 50 });
  });
  async function request(endpoint, body, { ip = '127.0.0.1', headers = {}, beforeBody } = {}) {
    const req = Object.assign(new PassThrough(), {
      method: body === undefined ? 'GET' : 'POST', url: '/api/stickers/' + endpoint,
      socket: { remoteAddress: ip }, headers: { host: 'localhost', 'content-type': 'application/json', ...headers },
    });
    const res = { setHeader() {}, writeHead(status) { this.status = status; }, end(raw) { this.body = Buffer.isBuffer(raw) ? { bytes: raw } : JSON.parse(raw); } };
    const pending = router.handle(req, res);
    beforeBody?.();
    req.end(JSON.stringify(body));
    await pending;
    return { status: res.status, ...res.body };
  }
  const item = async () => {
    const status = await request('status');
    assert.equal(status.status, 200, status.error);
    return status.emotions.find(e => e.key === target.emotion).items[0];
  };
  return { config, dataDir, file, service, calls, request, item };
}

test('总开关关闭时四个接口均不可用，构造和请求都不创建图库', async t => {
  const { service, request, dataDir, calls } = fixture(t, false);
  assert.equal(service.startMaintenance(), false);
  for (const endpoint of endpoints) assert.equal((await request(endpoint, {})).status, 404);
  assert.equal(fs.existsSync(dataDir), false);
  assert.equal(calls.length, 0);
});

test('管理接口仅限本机 POST，保留 Origin、JSON 和桥接 token 校验', async t => {
  const { request, calls } = fixture(t);
  for (const endpoint of endpoints) {
    assert.equal((await request(endpoint)).status, 404);
    assert.equal((await request(endpoint, {}, { headers: { origin: 'https://example.invalid' } })).status, 403);
    assert.equal((await request(endpoint, {}, { headers: { origin: 'http://localhost', 'content-type': 'text/plain' } })).status, 415);
    for (const token of ['', 'fixture-only']) {
      assert.equal((await request(endpoint, {}, { ip: '192.0.2.1', headers: { 'x-bot-token': token } })).status, 403);
    }
  }
  assert.equal((await request('claim', {})).status, 403);
  assert.equal((await request('match', { text: 'a'.repeat(65536) })).status, 413);
  assert.equal(calls.length, 0);
});

test('手写、匹配和重置共用内容哈希，返回候选只含公开字段，不访问视觉服务', async t => {
  const { request, item, calls, service } = fixture(t);
  const first = await item();
  assert.equal(first.hash, target.hash);
  assert.equal(first.metadata.source, 'pending');
  assert.equal((await request('meaning', { ...target, metadata: [] })).status, 400);
  const saved = await request('meaning', { ...target, metadata: { ...annotation, source: 'official' } });
  assert.equal(saved.status, 200, saved.error);
  assert.equal(saved.metadata.source, 'manual');
  assert.equal(saved.metadata.meaning, annotation.meaning);
  assert.deepEqual((await item()).metadata, saved.metadata);
  assert.equal((await request('match', { text: '   ' })).status, 400);
  const result = await request('match', { text: '击掌庆祝' });
  assert.equal(result.status, 200);
  assert.equal(result.items.length, 1);
  const [hit] = result.items;
  assert.deepEqual(Object.keys(hit).sort(), ['emotion', 'hash', 'id', 'metadata', 'name', 'reasons', 'score']);
  assert.equal(hit.id, target.name);
  assert.equal(hit.name, first.name);
  assert.equal(hit.hash, target.hash);
  assert.equal(hit.emotion, target.emotion);
  assert.deepEqual(hit.metadata, saved.metadata);
  assert.ok(Number.isFinite(hit.score));
  assert.ok(Array.isArray(hit.reasons) && hit.reasons.length > 0);
  const reset = await request('meaning', { ...target, reset: true });
  assert.deepEqual(reset.metadata, first.metadata);
  assert.deepEqual((await item()).metadata, first.metadata);
  assert.deepEqual((await request('match', { text: '击掌庆祝' })).items, []);
  assert.equal(service.jobs.size, 0);
  assert.equal(calls.length, 0);
});

test('识别只接受显式确认，检查配置和模型能力，草稿须再次保存才能生效', async t => {
  const { request, item, calls } = fixture(t);
  const first = await item();
  const recognize = confirm => request('recognize', { ...target, confirm });
  for (const confirm of [undefined, false, 'true', 1]) {
    assert.equal((await recognize(confirm)).status, 403);
  }
  vision.status = () => ({ configured: false });
  assert.match((await recognize(true)).error, /配置.*看图/);
  vision.status = () => ({ configured: true, supported: false });
  assert.match((await recognize(true)).error, /不支持/);
  assert.equal(calls.length, 0);
  vision.status = () => ({ configured: true, supported: true });
  const draft = await recognize(true);
  assert.equal(draft.status, 200, draft.error);
  assert.equal(calls.length, 1);
  assert.ok(calls[0].imageBase64);
  assert.match(calls[0].prompt, /visibleText/);
  assert.equal(draft.metadata.source, 'ai');
  assert.equal(draft.metadata.enabled, first.metadata.enabled);
  assert.equal(draft.metadata.meaning, annotation.meaning);
  assert.deepEqual((await item()).metadata, first.metadata);
  const saved = await request('meaning', { ...target, metadata: draft.metadata });
  assert.equal(saved.status, 200);
  assert.deepEqual((await item()).metadata, saved.metadata);
  assert.equal(saved.metadata.source, 'ai');
  await request('meaning', { ...target, metadata: { meaning: '手写内容' } });
  assert.equal((await request('meaning', { ...target, metadata: draft.metadata })).status, 409);
  assert.equal((await item()).metadata.meaning, '手写内容');
});

test('带微信尾标的本地 GIF 可识别，只发送图像，原文件和内容指纹不变', async t => {
  const { request, item, file, calls } = fixture(t);
  const tagged = Buffer.concat([gif, Buffer.from('wx' + 'id_' + 'a'.repeat(14))]);
  fs.writeFileSync(file, tagged);
  const row = await item();
  assert.equal(row.hash, digest(tagged));
  assert.equal(row.metadata.source, 'pending');
  const identity = { ...target, hash: row.hash, pendingOnly: true };
  assert.equal((await request('recognize', identity)).status, 403);
  assert.equal(calls.length, 0);
  const result = await request('recognize', { ...identity, confirm: true });
  assert.equal(result.status, 200, result.error);
  assert.equal(calls.length, 1);
  assert.deepEqual(Buffer.from(calls[0].imageBase64, 'base64'), gif);
  assert.equal((await request('meaning', { ...identity, metadata: result.metadata })).status, 200);
  assert.equal((await item()).metadata.source, 'ai');
  assert.deepEqual(fs.readFileSync(file), tagged);
});

test('GIF 尾部有未知内容或缺少结束符时仍拒绝识别', async t => {
  const { request, item, file, calls } = fixture(t);
  for (const bytes of [
    Buffer.concat([gif, Buffer.from('unexpected')]),
    Buffer.concat([gif.subarray(0, -1), Buffer.from('wx' + 'id_' + 'b'.repeat(14))]),
  ]) {
    fs.writeFileSync(file, bytes);
    await request('rescan', {});
    assert.equal((await item()).hash, undefined);
    const result = await request('recognize', { ...target, hash: digest(bytes), confirm: true });
    assert.notEqual(result.status, 200);
  }
  assert.equal(calls.length, 0);
});

test('识别异常与无效输出不泄漏模型原文，也不写入标注', async t => {
  const { request, item } = fixture(t);
  const first = await item();
  const recognize = () => request('recognize', { ...target, confirm: true });
  vision.describe = async () => { throw new Error('private-error'); };
  const failed = await recognize();
  assert.equal(failed.status, 502);
  assert.doesNotMatch(failed.error, /private-error/);
  for (const value of ['private-error', '{}', '{"meaning":" "}']) {
    vision.describe = async () => value;
    assert.equal((await recognize()).status, 422);
  }
  assert.deepEqual((await item()).metadata, first.metadata);
});

test('拒绝错误身份与同名换图，重扫后立即刷新哈希和匹配结果', async t => {
  const { request, file, item, calls } = fixture(t);
  await item();
  for (const endpoint of ['meaning', 'recognize']) {
    for (const change of [{ hash: undefined }, { hash: '0'.repeat(64) }, { emotion: 'cute' }, { name: '../示例.gif' }]) {
      const result = await request(endpoint, { ...target, ...change, confirm: true, metadata: annotation });
      assert.ok(result.status >= 400 && result.status < 500);
    }
  }
  await request('meaning', { ...target, metadata: annotation });
  const changed = Buffer.from(gif);
  changed[13] ^= 1;
  fs.writeFileSync(file, changed);
  assert.equal((await request('meaning', { ...target, reset: true })).status, 409);
  assert.equal((await request('recognize', { ...target, confirm: true })).status, 409);
  assert.equal((await request('rescan', {})).status, 200);
  assert.equal((await item()).hash, digest(changed));
  assert.equal((await item()).metadata.source, 'pending');
  assert.deepEqual((await request('match', { text: '击掌庆祝' })).items, []);
  assert.equal(calls.length, 0);
});

test('读正文期间切换开关使所有旧代请求失效，关停后不接受在途识别结果', async t => {
  const { request, config, service, item, calls } = fixture(t);
  await item();
  const beforeBody = () => {
    config.features.stickers = false;
    service.reconcile();
    config.features.stickers = true;
    service.reconcile();
  };
  for (const endpoint of endpoints) {
    const result = await request(endpoint, { ...target, metadata: annotation, confirm: true, text: '庆祝' }, { beforeBody });
    assert.equal(result.status, 409);
  }
  assert.equal(calls.length, 0);
  vision.describe = async () => { service.stop(); return JSON.stringify(annotation); };
  const stale = await request('recognize', { ...target, confirm: true });
  assert.ok([404, 409].includes(stale.status));
  assert.equal(stale.metadata, undefined);
});

test('维护完成启动索引，关停和关闭总开关都能阻止旧扫描重启索引', async t => {
  const { service, config } = fixture(t);
  const index = forConfig(config);
  let starts = 0, stops = 0;
  index.start = () => { starts++; };
  index.stop = () => { stops++; };
  await service.startMaintenanceNow();
  assert.equal(starts, 1);
  config.features.stickers = false;
  service.reconcile();
  assert.equal(stops, 1);
  config.features.stickers = true;
  service.reconcile();
  // stop() 会等待正在进行的维护结束；维护中的索引刷新只能触发关停，不能反过来等待 stop()，
  // 否则就是测试桩自己制造的自等待环路（真实索引 refresh 不调用 stop）。
  index.refresh = async () => { service.stop(); };
  await service.startMaintenanceNow();
  assert.equal(starts, 1);
  assert.equal(service.startMaintenance(), false);
  assert.equal(stops, 2);
});

test('未标注图片停用后仍属于待理解，重新启用不会产生虚假手写标注', async t => {
  const { item, request, service } = fixture(t);
  const existing = await item();
  for (const enabled of [false, true]) {
    const result = await request('meaning', { ...target, metadata: { ...existing.metadata, enabled } });
    assert.equal(result.status, 200);
    await forConfig(service.config).refresh();
    const current = await item();
    assert.equal(current.metadata.source, 'pending');
    assert.equal(current.metadata.enabled, enabled);
  }
});

test('删除前核对图片内容，防止误删同名替换图', async t => {
  const { file, request } = fixture(t);
  fs.writeFileSync(file, Buffer.from(gif).fill(21, 13, 14));
  assert.equal((await request('delete', target)).status, 409);
  assert.ok(fs.existsSync(file));
});

const info = { id: 'high-five', name: '击掌', category: '庆祝', author: '测试作者', version: '1.0.0',
  description: '测试图片', license: '仅供测试' };
async function makePack(t, overrides = {}) {
  const { request, item } = fixture(t);
  await item();
  const selection = { ...info, ...overrides, items: [{ ...target, id: target.name }] };
  assert.equal((await request('packs/export', selection)).status, 400);
  await request('meaning', { ...target, metadata: { ...annotation, visibleText: ['HIGH FIVE'] } });
  const result = await request('packs/export', selection);
  assert.equal(result.status, 200, result.error);
  assert.equal(result.filename, 'high-five-' + selection.version + '.zip');
  return result.data;
}

test('本地包从导出、预览、选图到确认回执和重发，无需联网或看图', async t => {
  t.mock.method(global, 'fetch', () => assert.fail('不应联网'));
  const data = await makePack(t);
  const { request, config, service, calls, file } = fixture(t);
  fs.unlinkSync(file);
  const preview = await request('packs/preview', { data });
  assert.equal(preview.status, 200, preview.error);
  assert.equal(preview.images[0].data, gif.toString('base64'));
  assert.equal(preview.rebuilt, 0);
  assert.deepEqual((await request('packs/list', {})).items, []);
  assert.equal((await request('packs/install', { data })).status, 403);
  assert.equal((await request('packs/install', { data, sha256: 'invalid', confirm: true })).status, 409);
  const installed = await request('packs/install', { data, sha256: preview.sha256, confirm: true });
  assert.equal(installed.status, 200, installed.error);
  const group = (await request('status')).emotions.find(e => e.packId === info.id);
  assert.equal(group.items[0].metadata.source, 'pack');
  const [hit] = (await request('match', { text: '击掌庆祝' })).items;
  assert.equal(hit.emotion, group.key);
  assert.deepEqual((await request('image?' + new URLSearchParams({ emotion: hit.emotion, name: hit.id }))).bytes, gif);
  const meanings = require('../src/adapters/stickerMeanings');
  const msg = { platform: 'wechat', chatId: 'test', text: '击掌庆祝' };
  const [choice] = meanings.choices(config, msg);
  const events = [];
  service.store = { appendEvent(key, event) { events.push(event); } };
  const job = service.plan(msg, choice.code, choice);
  assert.deepEqual(fs.readFileSync(service.claim(job.id).path), gif);
  service.ack(job.id, 'confirmed');
  assert.equal(fs.existsSync(job.path), false);
  assert.equal(events.at(-1).meaning, annotation.meaning);
  assert.deepEqual(events.at(-1).visibleText, ['HIGH FIVE']);
  assert.equal(meanings.choices(config, { text: '再发一次那张图' }, events)[0].hash, choice.hash);
  const second = service.plan(msg, choice.code, choice);
  assert.equal((await request('packs/enable', { id: info.id, enabled: false })).status, 200);
  assert.throws(() => service.claim(second.id));
  assert.equal(fs.existsSync(second.path), false);
  assert.deepEqual(meanings.choices(config, msg), []);
  assert.equal(calls.length, 0);
});

test('更新保留停用状态和个人标注，重建、重置和卸载不影响个人原图', async t => {
  const { request, file, config } = fixture(t);
  const id = info.id;
  const install = data => request('packs/install', { data, confirm: true });
  const data = await makePack(t);
  assert.equal((await install(data)).status, 200);
  assert.equal((await install(data)).status, 409);
  assert.equal((await install(await makePack(t, { author: '其他作者', version: '1.1.0' }))).status, 409);
  const first = (await request('status')).emotions.find(e => e.packId === id).items[0];
  const ref = { name: first.id, emotion: first.emotion, hash: first.hash };
  assert.equal((await request('meaning', { ...ref, metadata: { meaning: '我的击掌' } })).status, 200);
  await request('packs/enable', { id, enabled: false });
  assert.equal((await install(await makePack(t, { version: '1.1.0' }))).status, 200);
  const rebuilt = await request('packs/rebuild', { id });
  assert.equal(rebuilt.status, 200, rebuilt.error);
  await request('rescan', {});
  const [pack] = (await request('packs/list', {})).items;
  assert.equal(pack.enabled, false);
  assert.equal(pack.version, '1.1.0');
  assert.equal(forConfig(config).packItem(ref.emotion, ref.name).metadata.meaning, '我的击掌');
  assert.equal((await request('meaning', { ...ref, reset: true })).metadata.meaning, annotation.meaning);
  assert.equal((await request('packs/uninstall', { id })).status, 403);
  assert.equal((await request('packs/uninstall', { id, confirm: true })).status, 200);
  assert.deepEqual(fs.readFileSync(file), gif);
  assert.deepEqual((await request('packs/list', {})).items, []);
});

test('损坏包隔离并可移除，管理接口要求本机和总开关', async t => {
  const { request, config, dataDir } = fixture(t);
  const dir = path.join(dataDir, 'sticker-packs');
  fs.mkdirSync(dir);
  fs.writeFileSync(path.join(dir, 'empty.zip'), '');
  await request('rescan', {});
  assert.equal((await request('packs/list', {})).items[0].damaged, true);
  assert.equal((await request('packs/uninstall', { id: 'empty', confirm: true })).status, 200);
  assert.equal((await request('packs/list', {}, { ip: '192.0.2.1' })).status, 403);
  config.features.stickers = false;
  assert.equal((await request('packs/catalog', {})).status, 404);
});

test('市场下载绑定目录版本、摘要和预览，拒绝损坏文件和在途开关变更', async t => {
  const data = Buffer.from(await makePack(t), 'base64');
  const { request, service, config } = fixture(t);
  const pkg = { path: 'sticker-packs/high-five-1.0.0.zip', bytes: data.length, sha256: digest(data) };
  const item = { ...info, format: 'whale-sticker-pack/1', imageCount: 1, animatedCount: 1,
    vectorVersion: 1, dictionaryVersion: 1, package: pkg };
  const source = { id: info.id, version: info.version };
  let interrupt = false;
  let downloads = 0;
  t.mock.method(global, 'fetch', async (url, opts) => {
    assert.equal(opts.redirect, 'error');
    const root = 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/';
    if (interrupt) {
      config.features.stickers = false;
      service.reconcile();
      config.features.stickers = true;
      service.reconcile();
    }
    if (url === root + 'index-stickers.json') {
      return Response.json({ format: 'whale-sticker-catalog/1', items: [item] });
    }
    downloads++;
    assert.equal(url, root + pkg.path);
    return new Response(data);
  });
  assert.equal((await request('packs/catalog', {})).items.length, 1);
  const preview = await request('packs/preview', source);
  assert.equal(preview.sha256, pkg.sha256);
  const install = () => request('packs/install', { ...source, sha256: preview.sha256, confirm: true });
  pkg.sha256 = '0'.repeat(64);
  assert.equal((await install()).status, 409);
  pkg.sha256 = digest(data);
  interrupt = true;
  assert.equal((await install()).status, 409);
  assert.deepEqual((await request('packs/list', {})).items, []);
  interrupt = false;
  assert.equal((await install()).status, 200);
  assert.equal(downloads, 1);
});

test('手工移走包后不再暂存或发送旧图', async t => {
  const { request, dataDir, config, service, file } = fixture(t);
  fs.unlinkSync(file);
  await request('packs/install', { data: await makePack(t), confirm: true });
  const msg = { platform: 'wechat', chatId: 'test', text: '击掌庆祝' };
  const [choice] = require('../src/adapters/stickerMeanings').choices(config, msg);
  fs.unlinkSync(path.join(dataDir, 'sticker-packs', info.id + '.zip'));
  assert.equal(service.plan(msg, choice.code, choice), null);
  assert.equal(service.jobs.size, 0);
  await request('rescan', {});
  assert.deepEqual((await request('packs/list', {})).items, []);
});
