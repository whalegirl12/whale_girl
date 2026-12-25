 'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const temporal = require('../src/core/search/temporal');
const quality = require('../src/core/search/quality');
const { search } = require('../src/services/search');
const web = require('../src/adapters/search/web');
const bing = require('../src/adapters/search/bing');
const so360 = require('../src/adapters/search/so360');
const baike = require('../src/adapters/search/baike');
const lists = require('../src/adapters/search/lists');
const links = require('../src/adapters/links');
const { result } = require('../src/core/search/result');
const row = (title, snippet = '') => ({ title, snippet, url: 'https://example.org/list' });

test('相对年份使用指定年份，时效统计提问强制检索，陈述句放行', () => {
  assert.equal(temporal.anchorYears('今年去年前年', 2026), '2026年2025年2024年');
  assert.equal(temporal.requiredSearch('去年CS的top20'), true);
  assert.equal(temporal.requiredSearch('今年销量排名有哪些'), true);
  assert.equal(temporal.requiredSearch('我去年看过这个榜单'), false);
  assert.equal(temporal.requiredSearch('帮我写今年销量排名的虚构故事'), false);
});
test('年份不能成为相关性唯一依据，也不会用发表年份否决正确事件年份', () => {
  assert.equal(quality.relevanceScore('2025 CS top20', row('2025 年手机销量 top20')), 0);
  assert.equal(quality.relevanceScore('2025 CS top20', row('2024 CS top20')), 0);
  assert.equal(quality.relevanceScore('HLTV 2025 top20', row('HLTV Counter-Strike news')), 0);
  assert.equal(quality.relevanceScore('2025 CS top20 完整名单', row('2025 CS Rankings高校排名前20名单')), 0);
  assert.ok(quality.relevanceScore('2025 CS top20', { ...row('2025 CS top20'), publishedAt: '2026-01-10' }) > 0);
  assert.equal(temporal.matchesYears('2025 CS after:2026-01-01', row('2026 CS')), false);
});
test('路由误判时仍检索，用户年份覆盖模型错误年份，历史资料不受当前时效淘汰', async () => {
  const seen = [];
  const out = await search({ text: '去年CS的top20', now: new Date('2026-01-01T01:00Z'), timeZone: 'UTC', config: {timeoutMs: 1000} }, {
    route: async () => ({ need: false }),
    providers: { searchResult: async (q, opts) => { seen.push({q, opts}); return result([row('2024 CS top20'), row('2025 CS top20')]); } },
    fetchPage: async () => ({ok:false}),
  });
  assert.match(seen[0].q, /2025年/); assert.equal(seen[0].opts.maxAgeDays, null);
  assert.equal(out.items.length, 1); assert.equal(out.items[0].title, '2025 CS top20');
});
test('关闭联网或取消后不会强制请求，跨年按宿主时区转换', async () => {
  let query;
  const deps = { providers: { searchResult: async q => { query=q; return result([]); } } };
  const input = {text:'今年销量排名有哪些', now:new Date('2025-12-31T16:01Z'), timeZone:'Asia/Shanghai', force:true};
  await search({...input, config:{enabled:false}}, deps); assert.equal(query, undefined);
  await search(input, deps); assert.match(query, /2026/);
  query=undefined;
  await search({...input, signal:AbortSignal.abort()}, deps); assert.equal(query, undefined);
});
test('Bing 和 360 在任一来源完成前均已启动，保留成功来源', async t => {
  const started = [];
  let release;
  const gate = new Promise(resolve => {release=resolve;});
  t.mock.method(bing, 'search', async () => {started.push('bing'); await gate; return [row('显卡行情')];});
  t.mock.method(so360, 'search', async () => {started.push('360'); release(); throw Object.assign(new Error(), {code:'blocked'});});
  const out = await web.searchResult('显卡行情', {timeoutMs:1000});
  assert.deepEqual(started.slice(0,2), ['bing','360']); assert.equal(out.items.length,1);
  assert.ok(out.attempts.some(x => x.provider==='so360' && x.code==='blocked'));
});
test('百科仅在不足且为释义问题时补搜，限定站点不外溢', async t => {
  t.mock.method(bing, 'search', async()=>[]); t.mock.method(so360, 'search', async()=>[]);
  let count=0;
  t.mock.method(baike, 'search', async()=> {count++;return [row('绝绝子是什么意思','绝绝子是网络流行语，用于表达非常出色')];});
  assert.equal((await web.searchResult('绝绝子是什么意思')).items.length,1);
  assert.equal(count,1); await web.searchResult('绝绝子是什么意思 site:example.org'); assert.equal(count,1);
});
test('榜单读取真实受限解析线程，正文超过摘要长度并保留后续名次', async () => {
  const html='<title>2025 CS top20</title>'+Array.from({length:20},(_,i)=>'<p>第'+(i+1)+'名选手，2025 CS top20 完整排名资料。</p>').join('');
  const out = await lists.enrich('2025 CS top20', result([row('2025 CS top20')]), {timeoutMs:2000,deadline:Date.now()+2000}, {
    fetchPage: async()=>({ok:true,body:html}),
  });
  assert.match(out.items[0].snippet,/第20名/); assert.equal(out.items[0].contentKind,'article');
  assert.equal(links.isPrivateHost('127.0.0.1'),true);
});
test('榜单正文读取失败或年份冲突时保留原搜索摘要', async () => {
  const item=row('2025 CS top20','正确摘要');
  for (const spec of [{ok:false},{ok:true,body:'<p>2024 CS top20 的完整名单，资料中详细列出了排名。</p>'}]) {
    const out=await lists.enrich('2025 CS top20',result([item]),{timeoutMs:1000,deadline:Date.now()+1000},{fetchPage:async()=>spec});
    assert.deepEqual(out.items,[item]);
  }
});
