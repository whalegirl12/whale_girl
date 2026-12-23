'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite, validateTips } = require('../scripts/build-website');
const { collectPages } = require('../scripts/fetch-website-data');
const { syncSupporters } = require('../scripts/website-supporters');

const root = path.join(__dirname, '..');
const release = (tag, extra = {}) => ({
  tag_name: tag, name: `鲸鲸 ${tag} · 更新`, draft: false, prerelease: false,
  published_at: '2026-11-13T08:00:00Z', body: '## 修复\n- 保留所有说明。\n\n<script>alert(1)</script>',
  assets: [{ name: `whale-girl-${tag}-setup.exe`, size: 1024,
    browser_download_url: `https://github.com/whalegirl12/whale_girl/releases/download/${tag}/whale-girl-${tag}-setup.exe` }],
  ...extra,
});

async function main() {
  const profile = { ec: 200, data: { user: {
    url_slug: 'Banan1ce', user_id: 'a'.repeat(32),
    creator: { show_sponsor_list: 1, privacy_public_sponsor: 1 },
  } } };
  const previous = { syncedAt: '2026-11-12T20:00:00.000Z', names: ['上次公开昵称'] };
  const requested = [];
  const recent = { user_id: 'recent', name: '<公开昵称>', email: '不公开的字段' };
  const older = { user_id: 'older', name: '公开榜单的匿名显示名', avatar: '不公开的头像字段' };
  const synced = await syncSupporters(async url => {
    requested.push(url);
    if (url.pathname.endsWith('get-profile-by-slug')) return profile;
    const page = url.searchParams.get('page');
    return { ec: 200, data: { has_more: page === '1' ? 1 : 0, list: page === '1' ? [recent] : [older] } };
  });
  assert.equal(synced.source, 'live');
  assert.deepEqual(synced.snapshot.names, [older.name, recent.name], '从早到晚展示两页公开昵称');
  assert.deepEqual(requested.slice(1).map(url => [url.hostname, url.pathname, url.searchParams.get('page')]), [
    ['ifdian.net', '/api/creator/get-sponsors', '1'], ['ifdian.net', '/api/creator/get-sponsors', '2'],
  ]);

  const fallback = await syncSupporters(async url => {
    if (url.pathname.endsWith('get-profile-by-slug')) return profile;
    if (url.hostname === 'wgirl.zyyc.cc') return { ...previous, email: '不应带入公开快照' };
    // 页间数据变化导致重复时丢弃本轮，不发布可能漏人的名单。
    return { ec: 200, data: { has_more: 1, list: [recent] } };
  });
  assert.deepEqual(fallback, { source: 'previous', snapshot: previous });
  const disabled = await syncSupporters(async url => {
    assert.match(url.pathname, /get-profile-by-slug$/);
    return { ec: 200, data: { user: { ...profile.data.user,
      creator: { show_sponsor_list: 1, privacy_public_sponsor: 0 },
    } } };
  });
  assert.equal(disabled.source, 'live');
  assert.deepEqual(disabled.snapshot.names, [], '榜单转为不公开时不恢复旧名单');
  assert.deepEqual(await syncSupporters(async () => { throw new Error('模拟服务不可用'); }),
    { source: 'unavailable', snapshot: null });

  const pages = [];
  const collected = await collectPages(async page => {
    pages.push(page);
    return page === 1 ? Array.from({ length: 100 }, (_, i) => ({ id: i })) : [{ id: 100 }];
  });
  assert.equal(collected.length, 101, '完整读取多页，不截断为最近二十条');
  assert.deepEqual(pages, [1, 2]);

  const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-website-test-'));
  try {
    const latest = release('windows-v4.3.0');
    const old = release('v3.60');
    const preview = release('v4.2.0-rc.1', { prerelease: true });
    const data = { latest, releases: [latest, old, preview, release('v9.0.0', { draft: true })],
      fetchedAt: '2026-11-13T08:00:00Z', sourceCommit: 'a'.repeat(64), plugins: [{
        Id: 'text-counter', Name: '<测试插件>', Author: 'Banan1cee', Api: 5, Level: 2, Kind: 'plugin',
        Version: '1.0.0', MinAppVersion: '4.3.0', Description: '真实目录内容。', Sha256: 'b'.repeat(64),
        Provides: { 'tool.run@1': { mode: 'tool', scope: 'manual' } }, Calls: [], DataAccess: [],
        Download: 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/text-counter-1.0.0.zip',
        SourceIndex: 'index-v5.json',
      }] };
    buildSite({ root, output, data });
    const read = file => fs.readFileSync(path.join(output, file), 'utf8');
    const home = read('index.html');
    assert.match(home, /名单暂未同步/);
    assert.equal(fs.existsSync(path.join(output, 'supporters.json')), false);
    buildSite({ root, output, data: { ...data, supporters: { ...synced.snapshot, syncedAt: previous.syncedAt } } });
    const updatedHome = read('index.html');
    const updatedLedger = read('support/transparency/index.html');
    assert.match(updatedLedger, /id="public-supporters"/);
    assert.match(updatedLedger, /2 位公开支持者/);
    assert.match(updatedLedger, /<li>公开榜单的匿名显示名<\/li><li>&lt;公开昵称&gt;<\/li>/);
    assert.match(updatedLedger, /datetime="2026-11-12T20:00:00\.000Z"/);
    assert.doesNotMatch(updatedLedger, /暂未公布|<table|filter-status/);
    assert.match(updatedHome, /<ol [^>]*从早到晚[^>]*><li>公开榜单的匿名显示名<\/li><li>&lt;公开昵称&gt;<\/li><\/ol>/);
    assert.match(updatedHome, /<li>&lt;公开昵称&gt;<\/li>/);
    assert.match(updatedHome, /datetime="2026-11-12T20:00:00\.000Z">[^<]*04:00<\/time>（北京时间）/);
    assert.deepEqual(JSON.parse(read('supporters.json')), { syncedAt: previous.syncedAt, names: [older.name, recent.name] });
    assert.doesNotMatch(updatedHome, /不公开的字段|不公开的头像字段/);
    buildSite({ root, output, data });
    assert.equal(fs.existsSync(path.join(output, 'supporters.json')), false, '输出复用时移除旧快照');
    const latestPage = read('downloads/windows-v4.3.0/index.html');
    assert.match(home, /class="release-version">4\.3\.0/);
    assert.match(latestPage, /github\.com\/whalegirl12\/whale_girl\/releases\/download\/windows-v4\.3\.0\//);
    const archive = read('downloads/index.html');
    assert.ok(home.includes('href="./downloads/#android"'));
    assert.ok(archive.includes('id="android"'));
    assert.ok(archive.includes('仍在测试阶段，尚非正式版'));
    assert.ok(archive.includes('同时长按音量＋和音量－约 3 秒'));
    for (const suffix of ['.apk', '-arm64-v8a.apk']) {
      assert.ok(archive.includes('https://github.com/whalegirl12/whale_girl_android/releases/download/v0.7.3/WhaleGirl-0.7.3' + suffix + '"'));
    }
    const oldPage = read('downloads/v3.60/index.html');
    const guide = read('guide/index.html');
    assert.ok(oldPage.includes('href="../../guide/#recovery"'));
    assert.match(guide, /升级前的完整备份/);
    assert.match(guide, /memory-pre-v3/);
    assert.match(guide, /不能替代完整备份/);
    assert.match(guide, /WPF 启动器从 4\.2\.1 升到 4\.3 的历史流程/);
    assert.match(guide, /旧插件升级（4\.6\.0 起）/);
    assert.match(guide, /重新配置密钥并确认权限/);
    assert.match(guide, /plugin-pre-protocol/);
    assert.match(guide, /Windows WPF 启动器从 4\.2\.1 升到 4\.3 的历史流程/);
    assert.match(guide, /id="flutter-legacy-plugins"/);
    assert.match(guide, /预览全部升级/);
    assert.match(guide, /备份并全部升级/);
    assert.match(guide, /href="https:\/\/wgirl\.zyyc\.cc\/guide\/"/);
    assert.match(guide, /href="\.\.\/guide\/" aria-current="page"/);
    const topics = ['install', 'model', 'wechat-bridge', 'first-reply', 'workbench-43', 'troubleshooting', 'phone-control', 'plugins', 'data', 'recovery'];
    for (const topic of topics) {
      assert.ok(guide.includes(`href="#${topic}"`), `目录缺少 ${topic}`);
      assert.ok(guide.includes(`id="${topic}"`), `教程缺少章节锚点 ${topic}`);
    }
    for (const feature of ['wechat-options', 'personas', 'stickers', 'voice-send', 'moments', 'reminders'])
      assert.ok(guide.includes(`id="${feature}"`), `功能教程缺少章节 ${feature}`);
    assert.match(home, /id="phone-control" href="\.\/guide\/#phone-control"/);
    assert.match(archive, /href="\.\.\/guide\/#install"/);
    assert.match(read('sitemap.xml'), /<loc>https:\/\/wgirl\.zyyc\.cc\/guide\/<\/loc>/);
    assert.equal(read('CNAME').trim(), 'wgirl.zyyc.cc');
    assert.match(home, /rel="canonical" href="https:\/\/wgirl\.zyyc\.cc\/"/);
    for (const file of ['downloads/index.html', 'downloads/v3.60/index.html', 'guide/index.html', 'plugins/index.html',
      'plugins/text-counter/index.html', 'support/index.html', 'support/transparency/index.html', 'team/index.html']) {
      assert.doesNotMatch(read(file), /class="page-brand-line"|class="page-brand-location"/,
        '子页面不再显示重复的品牌及页面名称横栏');
    }
    for (const page of [home, archive, oldPage, read('team/index.html')]) {
      assert.doesNotMatch(page, /class="github-button"|class="github-stars"/);
    }
    for (const page of [home, archive, oldPage]) {
      assert.doesNotMatch(page, /star-prompt|送我们一颗小星星|无需 Star 也能下载|去 GitHub 点个 Star/);
    }
    assert.match(home, /团队成员/);
    assert.doesNotMatch(home, /作者有话说|待作者确认|网站寄语草稿/);
    assert.match(home, /感谢每一位为鲸鲸贡献代码/);
    assert.match(archive, /\.\/v3\.60\//);
    assert.match(archive, /预览版/);
    assert.doesNotMatch(archive, /v9\.0\.0/);
    assert.match(oldPage, /releases\/download\/v3\.60\/whale-girl-v3\.60-setup\.exe/);
    assert.doesNotMatch(oldPage, /releases\/latest|<script>alert/);
    assert.match(oldPage, /&lt;script&gt;/, '发行说明按文本安全展示');
    assert.match(read('plugins/text-counter/index.html'), /&lt;测试插件&gt;/);
    assert.match(read('plugins/text-counter/index.html'), /从本地安装/);
    assert.match(read('support/index.html'), /https:\/\/afdian\.com\/a\/Banan1ce/);
    assert.match(read('support/index.html'), /团队创作打赏/);
    assert.match(read('support/transparency/index.html'), /名单暂未同步/);
    assert.match(read('support/transparency/index.html'), /逐笔打赏明细待核对后公布/);
    assert.doesNotMatch(read('support/transparency/index.html'), /<table|filter-status/);
    assert.doesNotMatch(read('support/transparency/index.html'), /累计打赏[^<]*0/);
    const team = read('team/index.html');
    assert.ok(home.includes('class="repo-star" href="https://github.com/whalegirl12/whale_girl"'));
    assert.ok(!home.includes('class="star-count"'), '没有 Star 数据时仍保留仓库入口');
    assert.ok(home.includes('--seaside-preview:url(data:image/jpeg;base64,'));
    for (const page of [home, team]) {
      assert.ok(page.includes('href="https://github.com/whalegirl12"') && page.includes('@whalegirl12'));
      assert.ok(!page.includes('images/team/Banan1cee.png'));
      assert.equal((page.match(/srcset="data:image\/webp;base64,/g) || []).length, 3);
    }
    assert.match(team, /Muzi0336/);
    assert.match(team, /记忆系统开发/);
    const thanks = team.indexOf('致谢与贡献者');
    assert.ok(thanks > 0 && team.indexOf('lx-1203') > thanks);
    assert.doesNotMatch(team.slice(0, thanks), /lx-1203/);

    // 每个生成页的本地资源、导航和详情链接都应可用，包含多层目录。
    function checkLinks(dir) {
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const file = path.join(dir, entry.name);
        if (entry.isDirectory()) checkLinks(file);
        else if (file.endsWith('.html')) {
          for (const match of fs.readFileSync(file, 'utf8').matchAll(/(?:href|src)="([^"#]+)"/g)) {
            const url = match[1].split('#')[0];
            if (/^(?:https?:|mailto:)/.test(url)) continue;
            const target = path.resolve(path.dirname(file), url);
            assert.ok(fs.existsSync(target), `${path.relative(output, file)}: 本地链接失效 ${url}`);
          }
        }
      }
    }
    checkLinks(output);
    buildSite({ root, output, data: { ...data, latest: { ...latest,
      body: '说明<!<!-- 内部注释 -->--><script>仅显示文本</script>',
    } } });
    const commentPage = read('downloads/windows-v4.3.0/index.html');
    assert.doesNotMatch(commentPage, /&lt;!--/, '移除注释时不拼接出新的注释起始标记');
    assert.match(commentPage, /&lt;script&gt;仅显示文本&lt;\/script&gt;/);
    const scriptPlugin = { ...data.plugins[0], Id: 'script-tool', Name: '脚本工具', Api: 5, Level: 4,
      Kind: 'plugin', MinAppVersion: '4.3.1', SourceIndex: 'index-v5.json', Calls: [], DataAccess: [],
      Download: 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/script-tool-1.0.0.zip' };
    buildSite({ root, output, data: { ...data, plugins: [...data.plugins, scriptPlugin] } });
    const scriptPage = read('plugins/script-tool/index.html');
    assert.match(scriptPage, /4 级插件拥有完整系统权限/);
    assert.match(scriptPage, /等级/);
    assert.match(scriptPage, /功能尚未正式发布/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...scriptPlugin, Permissions: ['system.full'] }] } }), /旧接口/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...scriptPlugin, SourceIndex: 'index-v3.json' }] } }), /清单/);
    buildSite({ root, output, data: { ...data, plugins: [{ ...scriptPlugin, MinAppVersion: '4.3.0' }] } });
    assert.match(read('plugins/index.html'), /data-kind="plugin"/);
    assert.doesNotMatch(read('plugins/script-tool/index.html'), /功能尚未正式发布/);
    buildSite({ root, output, data: { ...data, supporters: synced.snapshot }, tips: { updatedAt: '2026-11-13', entries: [
      { id: 'tip-example-a', date: '2026-11-12', amountMinor: 10, currency: 'CNY', consent: false },
      { id: 'tip-example-b', date: '2026-10-12', amountMinor: 20, currency: 'CNY', consent: true, name: '<示意昵称>', message: '<script>不可执行</script>' },
    ] } });
    const populatedTips = read('support/transparency/index.html');
    assert.match(populatedTips, /id="public-supporters"/);
    assert.match(populatedTips, /<table class="tips-table">/);
    assert.match(populatedTips, /<strong>2 笔<\/strong>/);
    assert.doesNotMatch(populatedTips, /逐笔打赏明细待核对后公布/);
    assert.match(populatedTips, /¥0\.30/, '按整数分汇总，不产生浮点尾数');
    assert.match(populatedTips, /匿名支持者/);
    assert.match(populatedTips, /data-month="10"/);
    assert.match(populatedTips, /&lt;示意昵称&gt;/);
    assert.doesNotMatch(populatedTips, /<script>不可执行/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...data.plugins[0], Id: '../escape' }] } }), /插件/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...data.plugins[0], Download: 'javascript:alert(1)' }] } }), /下载/);
    assert.throws(() => buildSite({ root, output, data: { ...data, releases: [release('../escape')] } }), /版本/);
  } finally {
    fs.rmSync(output, { recursive: true, force: true });
  }
  assert.throws(() => validateTips({ updatedAt: null, entries: [{ amountMinor: 100 }] }), /公示/);
  assert.throws(() => validateTips({ updatedAt: '2026-11-13', entries: [
    { id: 'tip-1', date: '2026-11-12', amountMinor: 100, currency: 'CNY', name: '未同意的昵称', consent: false },
  ] }), /匿名/);
  assert.throws(() => validateTips({ updatedAt: '2026-11-13', entries: [
    { id: 'tip-1', date: '2026-11-12', amountMinor: 1.5, currency: 'CNY', consent: false },
  ] }), /金额/);
  assert.throws(() => validateTips({ updatedAt: '2026-13-01', entries: [] }), /公示/);
  assert.throws(() => validateTips({ updatedAt: '2026-11-13', entries: [
    { id: 'tip-example', date: '2026-11-12', amountMinor: 100, currency: 'CNY', consent: false, orderId: 'must-not-be-public' },
  ] }), /非公开/);
  console.log('website hub: pagination, native pages, exact downloads, escaping, team, tips and links passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
