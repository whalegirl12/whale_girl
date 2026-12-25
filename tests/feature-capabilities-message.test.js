'use strict';

/**
 * 发送能力（message.send@1）的验收。
 *
 * 重点不是「能排进队列」，而是：队列项必须绑定调用方的插件身份与安装包摘要，
 * 返回结构只能表达 queued 且 confirmed 恒为 false，不能暗示已送达。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { UnifiedCapabilityDispatcher } = require('../src/services/unifiedCapabilityDispatcher');
const { createFeatureCapabilities } = require('../src/services/features');
const { loadConfig } = require('../src/infra/config');
const { StickerService } = require('../src/services/stickerService');
const remoteImage = require('../src/services/remoteImage');

const PNG_BASE64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII=';
const IMAGE_URL = 'https://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image';
const imagePlugin = () => ({ id: 'img', packageHash: 'h', epoch: 'e', authRevision: 'a',
  calls: ['message.sendImage@1', 'message.status@1'] });

function fixture(enqueueNow) {
  const sent = [];
  const runtime = {
    reminders: {
      enqueueNow(args) {
        sent.push(args);
        return enqueueNow ? enqueueNow(args) : { id: 'rem-1', dueAt: 1, status: 'pending' };
      },
    },
  };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  return { dispatcher, sent };
}

const plugin = id => ({ id, packageHash: `hash-${id}`, epoch: `epoch-${id}`,
  authRevision: `auth-${id}`, calls: ['message.send@1'] });

test('message.send@1 排进队列，返回 {id,status:"queued",confirmed:false} 且绑定插件身份', async () => {
  const { dispatcher, sent } = fixture();
  const out = await dispatcher.invokeHost('message.send@1', {
    chatId: 'wxid_fixture', text: '你好，这是插件发的', name: '小助手', chatType: 'group', delivery: 'voice',
  }, { plugin: plugin('sender') });
  assert.deepEqual(out, { id: 'rem-1', status: 'queued', confirmed: false });
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0], {
    wxid: 'wxid_fixture', name: '小助手', chatType: 'group', text: '你好，这是插件发的',
    kind: 'plugin', pluginId: 'sender', pluginHash: 'hash-sender', pluginEpoch: 'epoch-sender',
    pluginAuthRevision: 'auth-sender', pluginCall: 'message.send@1',
    pluginCalls: ['message.send@1'], delivery: 'voice',
  });
  // 不是送达：没有 delivered / sent 这类字段，confirmed 只能是 false。
  assert.equal(Object.hasOwn(out, 'delivered'), false);
});

test('文本消息默认 delivery=text、chatType=private，安装包摘要取 packageHash', async () => {
  const { dispatcher, sent } = fixture();
  await dispatcher.invokeHost('message.send@1', { chatId: 'wxid_a', text: '在吗' }, { plugin: plugin('plain') });
  assert.equal(sent[0].delivery, 'text');
  assert.equal(sent[0].chatType, 'private');
  assert.equal(sent[0].pluginHash, 'hash-plain');
});

test('没有插件上下文、缺字段或输入不是对象都拒绝，不写队列', async () => {
  const { dispatcher, sent } = fixture();
  await assert.rejects(dispatcher.invokeHost('message.send@1', { chatId: 'c', text: 'x' }),
    { code: 'plugin_required' });
  await assert.rejects(dispatcher.invokeHost('message.send@1', { chatId: 'c' },
    { plugin: plugin('a') }), { code: 'invalid_host_capability_input' });
  await assert.rejects(dispatcher.invokeHost('message.send@1', { text: 'x' },
    { plugin: plugin('a') }), { code: 'invalid_host_capability_input' });
  await assert.rejects(dispatcher.invokeHost('message.send@1', { chatId: 'c', text: '   ' },
    { plugin: plugin('a') }), { code: 'invalid_host_capability_input' });
  await assert.rejects(dispatcher.invokeHost('message.send@1', 'not-an-object',
    { plugin: plugin('a') }), { code: 'invalid_host_capability_input' });
  assert.deepEqual(sent, []);
});

test('插件没声明就不能发；message.submit@1 保持关闭', async () => {
  const { dispatcher } = fixture();
  await assert.rejects(dispatcher.invokeHost('message.send@1', { chatId: 'c', text: 'x' },
    { plugin: { id: 'undeclared', packageHash: 'h', calls: [] } }), { code: 'host_capability_not_declared' });
  await assert.rejects(dispatcher.invokeHost('message.submit@1', { chatId: 'c', text: 'x' },
    { plugin: { id: 'reserved', packageHash: 'h', calls: ['message.submit@1'] } }), { code: 'host_capability_disabled' });
});

test('异常长的队列项 id 会被截断到输出 schema 的 80 字符上限', async () => {
  // 截断而不是报错：队列项已经写进去了，这里再把整个调用判失败只会让插件误以为没排队。
  const { dispatcher } = fixture(() => ({ id: 'x'.repeat(120), status: 'pending' }));
  const out = await dispatcher.invokeHost('message.send@1', { chatId: 'c', text: 'x' }, { plugin: plugin('a') });
  assert.equal(out.id.length, 80);
  assert.equal(out.status, 'queued');
  assert.equal(out.confirmed, false);
});

test('message.sendImage@1 只下载受控梗 Wiki 图片并排入表情队列', async t => {
  const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'whale-send-image-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const queued = [];
  const runtime = {
    config: { root, sticker: { dir: 'data/stickers' } },
    fetchImpl: async url => {
      assert.equal(url, 'https://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image');
      return new Response(Buffer.from(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII=',
        'base64',
      ), { headers: { 'content-type': 'image/png' } });
    },
    stickerService: {
      enqueueImage(file, chat, attribution, chatUsername) {
        queued.push({ file, chat, attribution, chatUsername });
        return { id: 'sticker-1' };
      },
    },
  };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  const out = await dispatcher.invokeHost('message.sendImage@1', {
    chatId: 'wxid_a',
    name: '测试会话',
    url: 'https://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image',
  }, { plugin: { id: 'img', packageHash: 'h', epoch: 'e', authRevision: 'a', calls: ['message.sendImage@1'] } });
  assert.deepEqual(out, { id: 'sticker-1', status: 'queued', confirmed: false });
  assert.equal(queued.length, 1);
  assert.equal(queued[0].chat, '测试会话');
  assert.equal(queued[0].chatUsername, 'wxid_a', 'canonical chatId 必须单独交给桥接定位');
  assert.equal(queued[0].attribution.pluginCall, 'message.sendImage@1');
  assert.match(queued[0].file, /data[\\/]stickers[\\/]梗Wiki[\\/][0-9a-f]{64}\.png$/);
  assert.equal(fs.existsSync(queued[0].file), true);
});

test('message.sendImage@1 拒绝非梗 Wiki URL、重定向和非图片', async t => {
  const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'whale-send-image-bad-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const runtime = {
    config: { root, sticker: { dir: 'data/stickers' } },
    fetchImpl: async () => new Response('not image', { status: 200, headers: { 'content-type': 'text/plain' } }),
    stickerService: { enqueueImage() { throw new Error('must not queue'); } },
  };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  const plugin = { id: 'img', packageHash: 'h', epoch: 'e', authRevision: 'a', calls: ['message.sendImage@1'] };
  await assert.rejects(dispatcher.invokeHost('message.sendImage@1', {
    chatId: 'c', url: 'http://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image',
  }, { plugin }), { code: 'invalid_image_url' });
  runtime.fetchImpl = async () => new Response('', { status: 302, headers: { location: 'https://example.com/' } });
  await assert.rejects(dispatcher.invokeHost('message.sendImage@1', {
    chatId: 'c', url: 'https://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image',
  }, { plugin }), { code: 'image_redirect_blocked' });
  runtime.fetchImpl = async () => new Response('plain', { status: 200, headers: { 'content-type': 'text/plain' } });
  await assert.rejects(dispatcher.invokeHost('message.sendImage@1', {
    chatId: 'c', url: 'https://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image',
  }, { plugin }), { code: 'invalid_image' });
});

test('message.status 回执只属于同一安装和授权代次，排队与未确认均不算送达',async()=>{
 const p={...plugin('owner'),calls:['message.status@1','message.send@1']};
 const d=new UnifiedCapabilityDispatcher({plugins:{isApproved:()=>true}});const item={id:'owned',kind:'plugin',pluginId:p.id,pluginHash:p.packageHash,pluginEpoch:p.epoch,pluginAuthRevision:p.authRevision,status:'pending',finishedAt:0,text:'不公开的正文',error:'private path'};
 const handlers=createFeatureCapabilities({reminders:{items:[item]}});for(const [n,h] of Object.entries(handlers))d.defineHost(n,h);
 for(const [state,status,confirmed] of [['pending','queued',false],['retry','queued',false],['sending','sending',false],['unconfirmed','unconfirmed',false],['failed','failed',false],['canceled','canceled',false],['done','done',true]]){item.status=state;assert.deepEqual(await d.invokeHost('message.status@1',{id:'owned'},{plugin:p}),{id:'owned',status,confirmed});}
 for(const other of [{...p,id:'other'},{...p,packageHash:'new'},{...p,epoch:'new'},{...p,authRevision:'new'}])assert.deepEqual(await d.invokeHost('message.status@1',{id:'owned'},{plugin:other}),{id:'owned',status:'unknown',confirmed:false});
 // finishedAt 只描述终态；排队中即使旧数据里有时间戳也不能返回，完成态才返回真实完成时间。
 item.finishedAt=1760000001000;
 item.status='done';
 assert.deepEqual(await d.invokeHost('message.status@1',{id:'owned'},{plugin:p}),
   {id:'owned',status:'done',confirmed:true,finishedAt:1760000001000});
 item.status='pending';
 assert.deepEqual(await d.invokeHost('message.status@1',{id:'owned'},{plugin:p}),
   {id:'owned',status:'queued',confirmed:false});
});

test('message.sendImage 复用受管附件队列，状态查询仍按插件归属隔离', async () => {
  const calls = [];
  const job = { id: 'image-1', status: 'queued', at: 1760000000000, pluginId: 'imager', pluginHash: 'hash-imager',
    pluginEpoch: 'epoch-imager', pluginAuthRevision: 'auth-imager' };
  const stickerService = {
    jobs: new Map([[job.id, job]]),
    enqueueImage(file, chat, attribution, chatUsername) {
      calls.push({ file, chat, attribution, chatUsername });
      return job;
    },
  };
  const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'whale-send-image-status-'));
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  const handlers = createFeatureCapabilities({
    config: { root, sticker: { dir: 'data/stickers' } },
    fetchImpl: async () => new Response(Buffer.from(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZQmcAAAAASUVORK5CYII=',
      'base64',
    ), { headers: { 'content-type': 'image/png' } }),
    reminders: { items: [] },
    stickerService,
  });
  for (const [name, handler] of Object.entries(handlers)) dispatcher.defineHost(name, handler);
  const p = { id: 'imager', packageHash: 'hash-imager', epoch: 'epoch-imager',
    authRevision: 'auth-imager', calls: ['message.sendImage@1', 'message.status@1'] };
  assert.deepEqual(await dispatcher.invokeHost('message.sendImage@1',
    { chatId: 'wxid_a', name: '阿海', url: 'https://api.gengwiki.com/v1/stickers/123e4567-e89b-42d3-a456-426614174000/image' },
    { plugin: p }),
  { id: 'image-1', status: 'queued', confirmed: false });
  assert.equal(calls[0].chat, '阿海');
  assert.equal(calls[0].chatUsername, 'wxid_a');
  assert.equal(calls[0].attribution.pluginCall, 'message.sendImage@1');
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: 'image-1' }, { plugin: p }),
    { id: 'image-1', status: 'queued', confirmed: false });
  job.status = 'confirmed';
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: 'image-1' }, { plugin: p }),
    { id: 'image-1', status: 'done', confirmed: true });
  job.finishedAt = 1760000004321;
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: 'image-1' }, { plugin: p }),
    { id: 'image-1', status: 'done', confirmed: true, finishedAt: 1760000004321 });
});

test('message.sendImage@1 文件分支：enqueueFile 的第二参是 canonical chatId、第三参才放显示名', async () => {
  const calls = [];
  const runtime = {
    stickerService: {
      enqueueFile(source, chat, chatName, attribution) {
        calls.push({ source, chat, chatName, attribution });
        return { id: 'file-1' };
      },
      enqueueImage() { throw new Error('文件分支不应当下载图片'); },
    },
  };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  const p = imagePlugin();
  assert.deepEqual(await dispatcher.invokeHost('message.sendImage@1',
    { chatId: 'wxid_a', name: '阿海', file: 'C:/tmp/source.png' }, { plugin: p }),
  { id: 'file-1', status: 'queued', confirmed: false });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].source, 'C:/tmp/source.png');
  assert.equal(calls[0].chat, 'wxid_a');
  assert.equal(calls[0].chatName, '阿海');
  assert.equal(calls[0].attribution.pluginCall, 'message.sendImage@1');

  await dispatcher.invokeHost('message.sendImage@1', { chatId: 'wxid_b', file: 'C:/tmp/source.png' }, { plugin: p });
  assert.equal(calls[1].chat, 'wxid_b');
  assert.equal(calls[1].chatName, 'wxid_b', '没给 name 时显示名回退为 chatId');
});

test('真实 StickerService：sendImage 两分支写对 chat/chatUsername，完成时间只在终态出现', async t => {
  const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'whale-send-image-real-'));
  const cfg = loadConfig({ root, env: {} });
  cfg.root = root;
  cfg.features.stickers = true;
  cfg.sticker.mode = 'category';
  let clock = 1760000000000;
  const service = new StickerService(cfg, { now: () => clock });
  service.pluginAllowed = () => true;
  t.after(async () => {
    await service.stop();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  });
  const runtime = {
    config: cfg,
    reminders: { items: [] },
    fetchImpl: async () => new Response(Buffer.from(PNG_BASE64, 'base64'), { headers: { 'content-type': 'image/png' } }),
    stickerService: service,
  };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  const p = imagePlugin();
  const source = path.join(root, 'source.png');
  fs.writeFileSync(source, Buffer.from(PNG_BASE64, 'base64'));

  const fileOut = await dispatcher.invokeHost('message.sendImage@1',
    { chatId: 'wxid_a', name: '阿海', file: source }, { plugin: p });
  assert.equal(fileOut.status, 'queued');
  const fileJob = service.jobs.get(fileOut.id);
  assert.equal(fileJob.chat, '阿海');
  assert.equal(fileJob.chatUsername, 'wxid_a', '桥接拿 chatUsername 当 canonical，才能通过 resolve_target');
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: fileOut.id }, { plugin: p }),
    { id: fileOut.id, status: 'queued', confirmed: false });
  assert.equal(service.claim(fileOut.id).status, 'sending');
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: fileOut.id }, { plugin: p }),
    { id: fileOut.id, status: 'sending', confirmed: false });
  clock = 1760000005000;
  service.ack(fileOut.id, 'confirmed');
  assert.equal(service.jobs.get(fileOut.id).finishedAt, 1760000005000);
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: fileOut.id }, { plugin: p }),
    { id: fileOut.id, status: 'done', confirmed: true, finishedAt: 1760000005000 });

  clock = 1760000010000;
  const urlOut = await dispatcher.invokeHost('message.sendImage@1',
    { chatId: 'wxid_a', name: '阿海', url: IMAGE_URL }, { plugin: p });
  assert.notEqual(urlOut.id, fileOut.id);
  const urlJob = service.jobs.get(urlOut.id);
  assert.equal(urlJob.chat, '阿海');
  assert.equal(urlJob.chatUsername, 'wxid_a', 'URL 分支不能把 name 当唯一定位键');
  assert.match(urlJob.path, /data[\\/]stickers[\\/]梗Wiki[\\/][0-9a-f]{64}\.png$/);

  // 不传 canonical 的旧调用方保持原行为：只按显示名定位，chatUsername 留空。
  const plainFile = path.join(root, 'data', 'stickers', '梗Wiki', 'plain.png');
  fs.mkdirSync(path.dirname(plainFile), { recursive: true });
  fs.copyFileSync(source, plainFile);
  const legacy = service.enqueueImage(plainFile, '文件传输助手');
  assert.equal(legacy.chat, '文件传输助手');
  assert.equal(legacy.chatUsername, '');

  // 开关关闭导致的取消同样是终态，要记下取消时刻而不是创建时间。
  clock = 1760000011000;
  cfg.features.stickers = false;
  service.reconcile();
  assert.equal(service.jobs.get(urlJob.id).status, 'cancelled');
  assert.equal(service.jobs.get(urlJob.id).finishedAt, 1760000011000);
  assert.deepEqual(await dispatcher.invokeHost('message.status@1', { id: urlOut.id }, { plugin: p }),
    { id: urlOut.id, status: 'canceled', confirmed: false, finishedAt: 1760000011000 });
});

function downloadableFixture(t, fetchImpl) {
  const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'whale-send-image-stop-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  const queued = [];
  const runtime = {
    config: { root, sticker: { dir: 'data/stickers' } },
    fetchImpl,
    stickerService: {
      enqueueImage(...args) { queued.push(args); return { id: 'image-x' }; },
    },
  };
  const dispatcher = new UnifiedCapabilityDispatcher({ plugins: { isApproved: () => true } });
  for (const [name, handler] of Object.entries(createFeatureCapabilities(runtime))) dispatcher.defineHost(name, handler);
  return { dispatcher, queued };
}

function hangingFetch(onStart) {
  return (url, { signal }) => {
    onStart(signal);
    return new Promise((resolve, reject) => {
      signal.addEventListener('abort', () => reject(Object.assign(new Error('aborted'), { name: 'AbortError' })), { once: true });
    });
  };
}

test('message.sendImage@1 下载中取消：signal 透传，抛 capability_aborted 且不入队', async t => {
  let enteredResolve;
  const entered = new Promise(resolve => { enteredResolve = resolve; });
  let fetchSignal;
  const { dispatcher, queued } = downloadableFixture(t, hangingFetch(signal => {
    fetchSignal = signal;
    enteredResolve();
  }));
  const controller = new AbortController();
  const pending = assert.rejects(dispatcher.invokeHost('message.sendImage@1',
    { chatId: 'wxid_a', name: '阿海', url: IMAGE_URL },
    { plugin: imagePlugin(), signal: controller.signal }), { code: 'capability_aborted' });
  await entered;
  controller.abort();
  await pending;
  assert.equal(fetchSignal.aborted, true, '下载请求必须能收到取消信号');
  assert.deepEqual(queued, []);
});

test('message.sendImage@1 下载受 deadline 约束：超时抛 capability_timeout 且不入队', async t => {
  let fetchSignal;
  const { dispatcher, queued } = downloadableFixture(t, hangingFetch(signal => { fetchSignal = signal; }));
  const deadline = Date.now() + 120;
  await assert.rejects(dispatcher.invokeHost('message.sendImage@1',
    { chatId: 'wxid_a', url: IMAGE_URL }, { plugin: imagePlugin(), deadline }),
  { code: 'capability_timeout' });
  assert.equal(fetchSignal?.aborted, true, '截止时间到了要中止下载');
  assert.deepEqual(queued, []);
});

test('message.sendImage@1 落盘后、入队前再次检查取消，不把任务排给已取消的调用', async t => {
  const { dispatcher, queued } = downloadableFixture(t, async () => new Response(
    Buffer.from(PNG_BASE64, 'base64'), { headers: { 'content-type': 'image/png' } }));
  const controller = new AbortController();
  const originalSave = remoteImage.saveImage;
  remoteImage.saveImage = (...args) => {
    const file = originalSave(...args);
    controller.abort();
    return file;
  };
  try {
    await assert.rejects(dispatcher.invokeHost('message.sendImage@1',
      { chatId: 'wxid_a', name: '阿海', url: IMAGE_URL },
      { plugin: imagePlugin(), signal: controller.signal }), { code: 'capability_aborted' });
  } finally {
    remoteImage.saveImage = originalSave;
  }
  assert.deepEqual(queued, []);
});
