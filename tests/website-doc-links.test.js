'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite } = require('../scripts/build-website');

const root = path.join(__dirname, '..');
const release = {
  tag_name: 'windows-v4.3.0', name: '鲸鲸 4.3.0 · 更新', draft: false, prerelease: false,
  published_at: '2026-11-13T08:00:00Z', body: '## 修复\n- 示例说明', assets: [],
};
const plugin = (id, level) => ({
  Id: id, Name: id, Author: 'example', Api: 5, Level: level, Kind: 'plugin',
  Version: '1.0.0', MinAppVersion: '4.3.0', Description: '示例插件',
  Sha256: 'b'.repeat(64), Provides: { 'tool.run@1': { mode: 'tool', scope: 'manual' } },
  Calls: [], DataAccess: [],
  Download: `https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/${id}-1.0.0.zip`,
  SourceIndex: 'index-v5.json',
});

const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-website-doc-links-'));
try {
  const data = {
    latest: release, releases: [release], fetchedAt: '2026-11-14T00:00:00Z',
    sourceCommit: 'a'.repeat(40), plugins: [plugin('text-tool', 2), plugin('script-tool', 4)],
  };
  buildSite({ root, output, data });
  const read = file => fs.readFileSync(path.join(output, file), 'utf8');
  const pluginsPage = read('plugins/index.html');
  const guide = read('guide/index.html');
  const level2 = read('plugins/text-tool/index.html');
  const level4 = read('plugins/script-tool/index.html');

  for (const page of [pluginsPage, guide, level2, level4]) {
    assert.doesNotMatch(page, /docs\/插件协议\.md/, '失效的插件协议文档链接不应再出现');
    for (const match of page.matchAll(/https:\/\/github\.com\/whalegirl12\/whale_girl\/blob\/main\/(docs\/[^"#?]+)/g)) {
      const doc = decodeURIComponent(match[1]);
      assert.ok(fs.existsSync(path.join(root, doc)), `生成的页面指向不存在的文档：${doc}`);
    }
  }

  // 文案以当前统一插件协议和授权规则为准，不能退回旧 API 3/4 或实验总开关说法。
  assert.match(pluginsPage, /docs\/插件作者入门\.md/);
  assert.match(pluginsPage, /docs\/插件市场规范\.md/);
  assert.match(pluginsPage, /docs\/插件免责声明\.md/);
  for (const stale of [/API 3 Wasm/, /JavaScript API 4/, /实验总开关/, /GitHub 签署/, /远程撤回名单/, /新安全门禁/]) {
    assert.doesNotMatch(pluginsPage, stale);
  }
  assert.match(pluginsPage, /受限 Wasm/);
  assert.match(pluginsPage, /1–3 级/);
  assert.match(pluginsPage, /4 级 Node 插件/);
  assert.match(pluginsPage, /不是沙箱/);
  assert.match(pluginsPage, /插件、人设与主题/);
  assert.match(pluginsPage, /默认关闭/);
  assert.match(pluginsPage, /授予完整系统权限/);
  assert.match(pluginsPage, /whale_plugin/);
  assert.match(pluginsPage, /更新后需重新启用并重新确认权限/);
  assert.doesNotMatch(guide, /完整系统权限的 JavaScript 插件/);
  assert.match(guide, /4 级 Node 插件/);
  assert.match(level2, /受限 Wasm 文本工具（可用于只读 Agent 工具）/);
  assert.match(level4, /Node\.js 完整系统权限（不是沙箱）/);
  console.log('website doc links: current plugin protocol, levels, permissions and docs links passed');
} finally {
  fs.rmSync(output, { recursive: true, force: true });
}
