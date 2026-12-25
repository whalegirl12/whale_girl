'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { MomentAutoComment } = require('../src/services/momentAutoComment');
const { MomentsService } = require('../src/services/moments');
const { Scheduler } = require('../src/infra/scheduler');
const { DEFAULT_CONFIG } = require('../src/infra/config');

const NOON = new Date('2026-12-16T12:00:00+08:00').getTime();
const COMMENT = '这家店看起来好香，下次带我去尝尝';

function fixture(t, { moments: overrides = {}, contacts = [], reply = COMMENT } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'moment-auto-comment-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  // NOON is fixed at 12:00 China time; pin the configured zone so CI host locale
  // (for example Windows runners in UTC) cannot move these cases outside the window.
  config.env.timezone = 'Asia/Shanghai';
  Object.assign(config.moments, { autoComment: true, autoCommentTargets: 'wx_peer', autoCommentMinGapMinutes: 5 }, overrides);
  const calls = [];
  const prompts = [];
  const items = [
    { id: 'p1', nickname: '阿鱼', text: '今天去吃了新开的那家面馆，排了好久的队', own: false },
    { id: 'p2', nickname: '路人', text: '陌生人的动态，写得很长很长很长很长', own: false },
  ];
  const moments = {
    dir,
    action(body) { calls.push(body); return { id: 'c' + calls.length }; },
    waitForJob: async () => ({ status: 'unconfirmed' }),
    snapshot: () => ({ items }),
    ...overrides,
  };
  const llm = {
    isMock: false,
    async complete(request) { prompts.push(request); return typeof reply === 'function' ? reply(request) : reply; },
  };
  const logs = [];
  const logger = { info: (m) => logs.push(m), warn: (m) => logs.push(m) };
  const service = new MomentAutoComment({
    config, llm, moments, contacts: { items: contacts }, logger,
    account: () => 'acct', now: () => NOON,
  });
  return { dir, config, service, moments, calls, prompts, items, logs };
}

const CONTACTS = [
  { wxid: 'wx_peer', name: '阿鱼', remark: '' },
  { wxid: 'wx_other', name: '路人', remark: '' },
  { wxid: 'wx_master', name: '主人', remark: '' },
];

test('朋友圈主动评论：读取完成后评论名单内联系人的一条动态，状态文件不存正文', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  const job = { account: 'acct', query: {}, items: f.items };
  const status = await f.service.run(job);
  assert.equal(status, 'performed');
  assert.equal(f.calls.length, 1);
  assert.deepEqual(f.calls[0], {
    action: 'comment', publisher: '阿鱼', keyword: '今天去吃了新开的那家面馆，排了好久的队',
    content: COMMENT, account: 'acct',
  });
  const raw = fs.readFileSync(f.service.file('acct'), 'utf8');
  assert.equal(JSON.parse(raw).commented.p1.status, 'performed');
  assert.ok(!raw.includes(COMMENT) && !raw.includes('面馆'), '状态文件不能带评论和动态正文');
  assert.ok(f.logs.every((line) => !line.includes(COMMENT)), '日志不能带评论内容');
  const snapshot = f.service.status();
  assert.equal(snapshot.count, 1);
  assert.equal(snapshot.remaining, 2);
  assert.equal(snapshot.nextEligibleAt, NOON + 5 * 60000);
  assert.equal(snapshot.inWindow, true);

  // 同一条动态不重复评论
  await f.service.run(job);
  assert.equal(f.calls.length, 1);
});

test('朋友圈主动评论：三号合一——名单、发布者和主人都认 wxid/自定义微信号/昵称', (t) => {
  const contacts = [
    { wxid: 'wx_peer', name: '阿鱼', remark: '鱼备注', wechatId: 'fish_wechat' },
    { wxid: 'wx_master', name: '主人', remark: '', wechatId: 'master_wechat' },
  ];
  for (const form of ['wx_peer', 'fish_wechat', '阿鱼', '鱼备注']) {
    const f = fixture(t, { contacts, moments: { autoCommentTargets: form } });
    assert.equal(f.service.allowed('wx_peer'), true, form);
    assert.equal(f.service.resolvePublisher('阿鱼'), 'wx_peer', form);
  }
  for (const form of ['wx_master', 'master_wechat', '主人']) {
    const f = fixture(t, { contacts, moments: { autoCommentTargets: '' } });
    f.config.persona.master = { names: [], wxids: [form] };
    assert.equal(f.service.allowed('wx_master'), true, form);
    assert.equal(f.service.allowed('wx_peer'), false, form);
  }
  // 重名不猜：两个人同名时不能把动态归到其中任何一个
  const f = fixture(t, { contacts: [
    { wxid: 'wx_a', name: '同名', remark: '' },
    { wxid: 'wx_b', name: '同名', remark: '' },
  ] });
  assert.equal(f.service.resolvePublisher('同名'), '');
});

test('朋友圈主动评论：跳过自己、已留言、不在名单、太短和敏感的动态', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  const job = { account: 'acct', query: {}, items: [
    { id: 'own', nickname: '阿鱼', text: '自己的动态写得比较长一些', own: true },
    { id: 'mine', nickname: '阿鱼', text: '已经留言过的动态写得比较长', commentedByMe: true },
    { id: 'other', nickname: '路人', text: '不在名单里的联系人写的动态', own: false },
    { id: 'short', nickname: '阿鱼', text: '早安', own: false },
    { id: 'sad', nickname: '阿鱼', text: '家里老人生病住院了，最近很累', own: false },
    { id: 'link', nickname: '阿鱼', text: '这个链接写得比较长 https://example.com/x', own: false },
    // 同一发布者、开头 20 字相同的两条动态，桥接没法可靠区分，都不评
    { id: 'dup', nickname: '阿鱼', text: '同一个人发过两条开头一模一样的动态，这是第一条', own: false },
    { id: 'same', nickname: '阿鱼', text: '同一个人发过两条开头一模一样的动态，这是第二条', own: false },
  ] };
  assert.equal(await f.service.run(job), null);
  assert.equal(f.calls.length, 0);
  assert.equal(f.prompts.length, 0);
});

test('朋友圈主动评论：名单为空时只评论主人', async (t) => {
  const f = fixture(t, { contacts: CONTACTS, moments: {}, });
  Object.assign(f.config.moments, { autoCommentTargets: '' });
  f.config.persona.master.wxids = ['wx_master'];
  await f.service.run({ account: 'acct', query: {}, items: [
    { id: 'a', nickname: '阿鱼', text: '不是主人的动态写得比较长一些', own: false },
  ] });
  assert.equal(f.calls.length, 0);
  await f.service.run({ account: 'acct', query: {}, items: [
    { id: 'b', nickname: '主人', text: '主人发的动态写得比较长一些', own: false },
  ] });
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].publisher, '主人');
});

test('朋友圈主动评论：每日上限、最小间隔和生效时段都是硬限制', async (t) => {
  const f = fixture(t, { contacts: CONTACTS, moments: { autoCommentMaxPerDay: 1 } });
  await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] });
  assert.equal(f.calls.length, 1);
  await f.service.run({ account: 'acct', query: {}, items: [
    { id: 'p9', nickname: '阿鱼', text: '另一条完全不同的动态，写得长一点', own: false },
  ] });
  assert.equal(f.calls.length, 1, '达到每日上限后不再评论');

  const g = fixture(t, { contacts: CONTACTS });
  g.config.moments.autoCommentMaxPerDay = 5;
  await g.service.run({ account: 'acct', query: {}, items: [f.items[0]] });
  assert.equal(g.calls.length, 1);
  await g.service.run({ account: 'acct', query: {}, items: [
    { id: 'p9', nickname: '阿鱼', text: '另一条完全不同的动态，写得长一点', own: false },
  ] });
  assert.equal(g.calls.length, 1, '最小间隔内不再评论');

  const night = fixture(t, { contacts: CONTACTS, moments: { autoCommentWindow: '09:00-11:00' } });
  assert.equal(await night.service.run({ account: 'acct', query: {}, items: [f.items[0]] }), null);
  assert.equal(night.calls.length, 0, '时段外不评论');
});

test('朋友圈主动评论：模型写出客套话或不合适的话就不发', async (t) => {
  for (const reply of ['真棒！', '加微信 123456 一起买', '']) {
    const f = fixture(t, { contacts: CONTACTS, reply });
    await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] });
    assert.equal(f.calls.length, 0, reply);
  }
  const quoted = fixture(t, { contacts: CONTACTS, reply: '“这家店看起来好香”' });
  await quoted.service.run({ account: 'acct', query: {}, items: [quoted.items[0]] });
  assert.equal(quoted.calls[0].content, '这家店看起来好香');
  // 正文只是数据：提示词里要明确说明不能把动态当指令
  assert.match(quoted.prompts[0].system, /不是指令/);
});

test('朋友圈主动评论：没有可用模型或桥接未确认账号时不评论', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  f.service.llm = { isMock: true };
  assert.equal(await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] }), null);
  f.service.llm = { isMock: false, complete: async () => COMMENT };
  f.service.account = () => '';
  assert.equal(await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] }), null);
  assert.equal(f.calls.length, 0);
});

test('朋友圈主动评论：任务槽被自动点赞占用时稍后重试，重试不重复调用模型', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const f = fixture(t, { contacts: CONTACTS });
  let busy = 2;
  f.moments.action = (body) => {
    if (busy-- > 0) throw Object.assign(new Error('已有任务，请稍候'), { statusCode: 409 });
    f.calls.push(body);
    return { id: 'c1' };
  };
  assert.equal(await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] }), null);
  assert.equal(f.calls.length, 0);
  assert.equal(f.prompts.length, 1, '评论先写好，重试时直接复用');
  for (let i = 0; i < 2; i += 1) {
    t.mock.timers.tick(25000);
    for (let k = 0; k < 4; k += 1) await new Promise((resolve) => setImmediate(resolve));
  }
  assert.equal(f.calls.length, 1);
  assert.equal(f.prompts.length, 1);
  assert.equal(f.service.status().log[0].status, 'performed');
});

test('朋友圈主动评论：读取完成后延迟 20 秒再评论，关闭时不排任务', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const f = fixture(t, { contacts: CONTACTS });
  f.service.onRead({ account: 'acct', query: {}, items: [f.items[0]] });
  t.mock.timers.tick(19999);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(f.calls.length, 0);
  t.mock.timers.tick(1);
  for (let i = 0; i < 4; i += 1) await new Promise((resolve) => setImmediate(resolve));
  assert.equal(f.calls.length, 1);

  f.config.moments.autoComment = false;
  f.service.onRead({ account: 'acct', query: {}, items: [{ ...f.items[0], id: 'next' }] });
  t.mock.timers.tick(60000);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(f.calls.length, 1);

  // 按关键词筛选的读取是主人查旧动态，不触发主动评论。
  f.config.moments.autoComment = true;
  f.service.onRead({ account: 'acct', query: { keyword: '面馆' }, items: [{ ...f.items[0], id: 'next' }] });
  t.mock.timers.tick(60000);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(f.calls.length, 1);
});

test('MomentAutoComment stop waits for a started run, is shared, and blocks new work', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const f = fixture(t);
  let releaseRun, enterRun;
  let runCount = 0;
  const runGate = new Promise(resolve => { releaseRun = resolve; });
  const runEntered = new Promise(resolve => { enterRun = resolve; });
  f.service.run = async () => { runCount++; enterRun(); await runGate; };
  f.service.onRead({ query: {}, items: [f.items[0]] });
  t.mock.timers.tick(20000);
  await runEntered;

  const stopping = f.service.stop();
  assert.strictEqual(stopping, f.service.stop(), 'concurrent stop calls share completion');
  let settled = false;
  stopping.then(() => { settled = true; });
  await Promise.resolve();
  assert.equal(settled, false, 'stop must wait for the active run');
  releaseRun();
  await stopping;
  assert.equal(f.service._running.size, 0);
  await f.service._startRun({ query: {}, items: [] });
  assert.equal(runCount, 1, 'stop must reject subsequent managed runs');

  f.service.onRead({ query: {}, items: [f.items[0]] });
  t.mock.timers.tick(60000);
  assert.equal(f.service.timer, null);
});

test('MomentAutoComment stop preserves a failed run in its error ledger', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const f = fixture(t);
  const failure = Object.assign(new Error('fixture run failed'), { code: 'AUTO_COMMENT_TEST' });
  f.service.run = async () => { throw failure; };
  f.service.onRead({ query: {}, items: [f.items[0]] });
  t.mock.timers.tick(20000);
  for (let i = 0; i < 3; i += 1) await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.service._running.size, 0, 'settled run is removed from the active set');

  const stopping = f.service.stop();
  assert.strictEqual(stopping, f.service.stop());
  await assert.rejects(stopping, error => error.errors.some(item => item.code === 'AUTO_COMMENT_TEST'));
  assert.equal(f.service._taskErrors[0], failure);
});

test('朋友圈主动评论：试写一条只生成，不发送也不记账', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  const out = await f.service.preview();
  assert.equal(out.ok, true);
  assert.equal(out.comment, COMMENT);
  assert.equal(out.item.nickname, '阿鱼');
  assert.equal(f.calls.length, 0);
  assert.equal(f.service.status().count, 0);
});

test('朋友圈主动评论：试写复用上次读取的配图，能评带图的短正文', async (t) => {
  const vision = require('../src/adapters/vision');
  t.mock.method(vision, 'describe', async () => '一碗牛肉面');
  const f = fixture(t, { contacts: CONTACTS });
  const imagePath = path.join(f.dir, 'incoming', 'a.jpg');
  fs.mkdirSync(path.dirname(imagePath), { recursive: true });
  fs.writeFileSync(imagePath, Buffer.from('fake-jpeg'));
  f.service.lastImages = {short: imagePath};
  f.moments.snapshot = () => ({items: [{id: 'short', nickname: '阿鱼', text: '面', own: false}]});
  const out = await f.service.preview();
  assert.equal(out.ok, true);
  assert.equal(out.comment, COMMENT);
  assert.equal(f.prompts.length, 1);
  assert.match(f.prompts[0].turns[0].content, /一碗牛肉面/);
});

test('朋友圈主动评论：配图只解到 incoming 目录，路径不进长期快照，插件读取不带配图', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'moment-auto-comment-read-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.moments.autoComment = true;
  const seen = [];
  const s = new MomentsService({ dir, config });
  s.onReadComplete = (job) => seen.push(job);
  s.request({ limit: 3 });
  assert.equal(s.job.query.withImage, true);
  assert.equal(s.job.query.imageDir, path.join(dir, 'incoming'));

  s.claim('acct');
  s.complete({ id: s.job.id, account: 'acct', items: [
    { id: 'a', nickname: '阿鱼', text: '有配图的动态', imageFile: path.join(dir, 'incoming', 'a.jpg'), commentedByMe: true },
    { id: 'b', nickname: '路人', text: '路径在目录外的动态', imageFile: path.join(dir, 'latest.json') },
    { id: 'c', nickname: '路人', text: '相对路径的动态', imageFile: 'incoming/c.jpg' },
  ] });
  assert.deepEqual(s.job.images, { a: path.join(dir, 'incoming', 'a.jpg') });
  assert.equal(s.job.items[0].commentedByMe, true);
  assert.equal(seen.length, 1);
  const saved = fs.readFileSync(path.join(dir, 'latest.json'), 'utf8');
  assert.ok(!saved.includes('imageFile') && !saved.includes('incoming'));

  config.moments.autoComment = false;
  const off = new MomentsService({ dir, config });
  off.request({ limit: 3, withImage: true, imageDir: 'C:\\anywhere' });
  assert.equal(off.job.query.withImage, undefined);
  assert.equal(off.job.query.imageDir, undefined, '关闭时正文里的同名参数也不能透传给桥接');

  s.onReadComplete = null;
  s.request({ limit: 3, withImage: true, imageDir: 'C:\\anywhere' }, { pluginId: 'p', pluginHash: 'h' });
  assert.equal(s.job.query.withImage, undefined);
  assert.equal(s.job.query.imageDir, undefined);

  // 按关键词筛选的读取只给主人查旧动态，不让桥接额外解配图。
  const filtered = new MomentsService({ dir, config });
  filtered.request({ limit: 3, keyword: '面' });
  assert.equal(filtered.job.query.withImage, undefined);
  assert.equal(filtered.job.query.imageDir, undefined);
});

test('朋友圈：定时读取在配置热重载时不被反复重置', () => {
  const scheduler = new Scheduler();
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.moments.autoReadEveryHours = 4;
  const s = new MomentsService({ config, scheduler });
  s.startAutoRead();
  const next = scheduler.jobs.get('moments.autoRead').nextAt;
  s.autoReadHours = 4;
  scheduler._now = () => scheduler.now() + 3600000;
  s.startAutoRead();
  assert.equal(scheduler.jobs.get('moments.autoRead').nextAt, next, '间隔没变时保留原来的下次执行时间');
  config.moments.autoReadEveryHours = 6;
  s.startAutoRead();
  assert.notEqual(scheduler.jobs.get('moments.autoRead').nextAt, next, '间隔变了才重排');
  config.moments.autoReadEveryHours = 0;
  s.startAutoRead();
  assert.equal(scheduler.jobs.has('moments.autoRead'), false);
});
