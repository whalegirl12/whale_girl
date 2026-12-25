'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { render, notesFrom } = require('../scripts/render-website-releases');

const root = path.join(__dirname, '..');
const template = fs.readFileSync(path.join(root, 'website/index.html'), 'utf8');
const release = (tag, options = {}) => ({
  tag_name: tag,
  name: `鲸鲸 ${tag.replace(/^v/, '')} · 更新`,
  body: '## 修复\n- 修复窗口识别。',
  draft: false,
  prerelease: false,
  published_at: '2026-11-07T18:55:00Z',
  ...options,
});

const latest = release('v4.08.1', {
  name: '鲸鲸 4.08.1 · 微信账号窗口识别修复 <示例>',
  body: '## 修复\n- 修复窗口识别。\n- 保留双开账号校验。\n\n<!-- 内部注释 -->',
});
const stable = [
  release('4.0.5', { published_at: '2026-11-06T10:00:00Z' }),
  release('v4.0.8', { published_at: '2026-11-07T18:52:00Z' }),
  release('v4.0.7', { published_at: '2026-11-06T22:00:00Z' }),
];
const unpublished = [
  release('v4.0.9', { draft: true }),
  release('v4.1.0-rc1', { prerelease: true }),
  release('v4.2.0', { published_at: null }),
];
const html = render(template, latest, [...unpublished, ...stable, latest]);
const versions = [...html.matchAll(/class="release-version">([\d.]+)/g)].map(match => match[1]);
const links = [...html.matchAll(/class="release-row" href="([^"]+)"/g)].map(match => match[1]);

assert.deepEqual(versions, ['4.08.1', '4.0.8', '4.0.7'], '最新正式版在首位，再按发布时间列两条记录');
assert.deepEqual(links.map(link => link.split('/').at(-1)), ['v4.08.1', 'v4.0.8', 'v4.0.7']);
assert.match(html, /探索 4\.08\.1 的新变化/);
assert.match(html, /微信账号窗口识别修复 &lt;示例&gt;/);
assert.match(html, /修复窗口识别。 保留双开账号校验。/);
assert.match(html, /<time datetime="2026-11-08">2026\.11\.08<\/time>/, '日期按北京时间显示');
assert.doesNotMatch(html, /v4\.0\.9|v4\.1\.0-rc1|v4\.2\.0|内部注释|<!-- release:/);
assert.match(html, /href="\.\/downloads\/">下载中心<\/a>/);
assert.throws(() => render(template, unpublished[0], stable), /正式发行数据无效/);

/* 发布说明清理：标签和注释不能穿过，残余片段也不能留下 "<script"。 */
assert.deepEqual(notesFrom('## 修复\n- <b>加粗</b> 保持可读'), ['加粗 保持可读']);
assert.deepEqual(notesFrom('- <<script>script>alert(2)</script>'), ['script>alert(2)']);
assert.deepEqual(notesFrom('<!-- <script>x</script> -->\n- 正常说明'), ['正常说明']);
assert.ok(notesFrom('## 修复\n- a < b 的写法').every(note => !note.includes('<')),
  '孤立尖括号要丢掉，后面的文字保留');

const harsh = release('v4.1.4', {
  name: '鲸鲸 4.1.4 · <script>alert(1)</script>',
  body: '## 修复\n- <script>alert(3)</script>\n- <<script>script>alert(4)</script>',
});
const harshHtml = render(template, harsh, stable);
const harshRow = harshHtml.match(/<a class="release-row"[\s\S]*?<\/a>/)[0];
assert.doesNotMatch(harshRow, /<script/i, '标签片段不能进到页面里');

const pages = fs.readFileSync(path.join(root, '.github/workflows/pages.yml'), 'utf8');
assert.match(pages, /https:\/\/banan1cee\.github\.io\/whale_girl/);
assert.match(pages, /schedule:[\s\S]*cron:/);
assert.doesNotMatch(pages, /fetch-website-data\.js|build-website\.js/);
const verify = pages.indexOf('python3 scripts/unpack-public-site.py');
assert.ok(verify > 0 && verify < pages.indexOf('uses: actions/upload-pages-artifact@'));

console.log('website releases: stable selection, date, escaped HTML and Pages triggers passed');
