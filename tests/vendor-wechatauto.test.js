'use strict';

/**
 * vendor/wechatauto 门禁：固定进仓库的上游包必须自洽，且构建必须真的用它。
 *
 * 为什么要有这组断言：
 *   1. MANIFEST 是构建期唯一的完整性凭据。清单和文件对不上（多、少、改了内容），
 *      build-runtime.ps1 会 fail —— 但那只在构建机上跑；CI 里也要有一条，
 *      免得清单过期很久才被发现。
 *   2. .pyc 绝不能入库：Python 版本一变就会加载旧字节码，症状是「源码明明改了却不生效」。
 *   3. vendored 源码里不许出现 URL：防上游哪天塞进遥测 / 版本检查 / 自动更新。
 *   4. 构建脚本必须从 vendor 复制，而不是回头去 pip download 这个包。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');
const os = require('node:os');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const vendor = path.join(root, 'vendor');
const pkg = path.join(vendor, 'wechatauto');
const manifestPath = path.join(vendor, 'MANIFEST.sha256');

/** 递归列出 vendor/wechatauto 下的文件（相对 vendor/ 的 POSIX 路径） */
function listVendorFiles(dir = pkg) {
  const out = [];
  const walk = (d) => {
    for (const ent of fs.readdirSync(d, { withFileTypes: true })) {
      const full = path.join(d, ent.name);
      if (ent.isDirectory()) walk(full);
      else out.push(path.relative(vendor, full).split(path.sep).join('/'));
    }
  };
  walk(dir);
  return out.sort();
}

function readManifest() {
  const text = fs.readFileSync(manifestPath, 'utf8');
  const map = new Map();
  for (const line of text.split(/\r?\n/)) {
    if (!line.trim()) continue;
    const m = line.match(/^([0-9a-f]{64})  (.+)$/);
    assert.ok(m, 'MANIFEST 行格式必须是「<sha256>  <相对路径>」：' + line);
    map.set(m[2], m[1]);
  }
  return map;
}

test('vendor/wechatauto 已入库，且有 MANIFEST', () => {
  assert.ok(fs.existsSync(path.join(pkg, '__init__.py')), '缺少 vendor/wechatauto/__init__.py');
  assert.ok(fs.existsSync(manifestPath), '缺少 vendor/MANIFEST.sha256');
  assert.ok(fs.existsSync(path.join(vendor, 'README.md')), '缺少 vendor/README.md（说明来源与升级流程）');
});

test('vendored 文件与 MANIFEST.sha256 完全一致（多一个、少一个、改了内容都红）', () => {
  const expected = readManifest();
  const actual = listVendorFiles();
  assert.deepEqual(actual, [...expected.keys()].sort(), '实际文件清单与 MANIFEST 不一致');
  for (const rel of actual) {
    const hash = crypto.createHash('sha256').update(fs.readFileSync(path.join(vendor, rel))).digest('hex');
    assert.equal(hash, expected.get(rel), rel + ' 的哈希与 MANIFEST 对不上');
  }
});

test('vendor 下没有 .pyc、也没有 __pycache__', () => {
  const bad = [];
  const walk = (d) => {
    for (const ent of fs.readdirSync(d, { withFileTypes: true })) {
      const full = path.join(d, ent.name);
      if (ent.isDirectory()) {
        if (ent.name === '__pycache__') bad.push(path.relative(root, full));
        else walk(full);
      } else if (ent.name.endsWith('.pyc')) {
        bad.push(path.relative(root, full));
      }
    }
  };
  walk(vendor);
  assert.deepEqual(bad, [], 'vendor 里不该有字节码：' + bad.join('、'));
});

test('dist-info 齐全：METADATA 有 Version，licenses 非空', () => {
  const distInfo = path.join(pkg, 'dist-info');
  const metadata = path.join(distInfo, 'METADATA');
  assert.ok(fs.existsSync(metadata), '缺少 dist-info/METADATA');
  const text = fs.readFileSync(metadata, 'utf8');
  assert.match(text, /^Name: wechatauto-replica$/m, 'METADATA 的包名不对');
  assert.match(text, /^Version: 1\.3\.0\.13$/m, 'METADATA 的版本应是 1.3.0.13');
  for (const f of ['WHEEL', 'RECORD', 'entry_points.txt', 'top_level.txt']) {
    assert.ok(fs.existsSync(path.join(distInfo, f)), '缺少 dist-info/' + f);
  }
  const licenses = path.join(distInfo, 'licenses');
  assert.ok(fs.existsSync(licenses), '缺少 dist-info/licenses');
  assert.ok(fs.readdirSync(licenses).length > 0, 'dist-info/licenses 不该是空目录');
});

test('仓库内置 Windows runtime 与 vendor 都固定在 1.3.0.13', () => {
  const runtime = path.join(root, 'runtime');
  const manifest = JSON.parse(fs.readFileSync(path.join(runtime, 'manifest.json'), 'utf8'));
  const site = path.join(runtime, 'python', 'Lib', 'site-packages');
  const installedMetadata = fs.readFileSync(path.join(site,
    'wechatauto_replica-1.3.0.13.dist-info', 'METADATA'), 'utf8');
  const installedSource = fs.readFileSync(path.join(site, 'wechatauto', '__init__.py'), 'utf8');
  assert.equal(manifest.packages['wechatauto-replica'], '1.3.0.13');
  assert.match(installedMetadata, /^Version: 1\.3\.0\.13$/m);
  assert.match(installedSource, /^__version__ = ["']1\.3\.0\.13["']$/m);
  assert.deepEqual(fs.readdirSync(site).filter(name => /^wechatauto_replica-.*\.dist-info$/.test(name)),
    ['wechatauto_replica-1.3.0.13.dist-info']);
});

test('vendored wechatauto 提供桥接复用的拍一拍接口', () => {
  const source = fs.readFileSync(path.join(pkg, 'uia_driver.py'), 'utf8');
  for (const name of ['poke', '_find_friend_avatar', '_poke_menu_item', '_uia_click_menu_item', '_click_at']) {
    assert.match(source, new RegExp(`^    def ${name}\\(`, 'm'), `升级后缺少桥接复用的 ${name} 接口`);
  }
  const start = source.indexOf('    def poke(self,');
  const end = source.indexOf('    def _row_content_point', start);
  assert.ok(start > 0 && end > start, '找不到 poke 的实现范围');
  const body = source.slice(start, end);
  for (const token of ['_find_friend_avatar', '_click_at(*pos, right=True)', '_poke_menu_item', '_uia_click_menu_item']) {
    assert.ok(body.includes(token), `poke 实现应继续复用 ${token}`);
  }
  assert.doesNotMatch(body, /ScreenOCR/, '拍一拍菜单应走原生 UIA，不应退回 OCR');
});

test('Wechatauto 1.3.0.13 原生提供朋友圈修复，桥接不覆盖上游实现', () => {
  const vendorMoment = fs.readFileSync(path.join(pkg, 'moment.py'), 'utf8');
  assert.match(vendorMoment, /publisher_matches\s*=\s*not publisher/, '上游需按发布者联合筛选');
  assert.match(vendorMoment, /keyword_matches\s*=\s*not keyword/, '上游需按关键词联合筛选');
  assert.match(vendorMoment, /parse_feed\(r\["content"\], r\["user_name"\], tid=r\["tid"\]\)/,
    '数据库查询需将真实 tid 传入解析器');
  assert.match(vendorMoment, /def _like_open_status\(/, '上游需提供带状态的安全取消点赞路径');
  assert.match(vendorMoment, /allow_toggle: Optional\[bool\] = None/, '上游需显式控制切换按钮兜底');

  const compat = fs.readFileSync(path.join(root, 'bridge', 'moment_compat.py'), 'utf8');
  assert.doesNotMatch(compat, /Moment\._target_idx\s*=|Moment\._matches\s*=|MomentActionMenu\.like\s*=|MomentDB\.parse_feed\s*=/,
    '兼容层不应覆盖上游修复和新 API');
  assert.match(compat, /_invoke_action_menu/, '兼容层要接管右键兜底入口');
  assert.match(compat, /_whale_no_right_click/, '兼容层要明确关闭右键单元格兜底');

  const params = fs.readFileSync(path.join(pkg, 'param.py'), 'utf8');
  assert.match(params, /ENABLE_HOT_ACTIVATE:\s*bool\s*=\s*True/, '热激活开关默认应保持兼容');
  assert.match(params, /MOMENT_UNLIKE_TOGGLE_FALLBACK:\s*bool\s*=\s*False/,
    '取消点赞应默认关闭不确定状态下的切换按钮兜底');
});

test('requirements.txt 不再要求 wechatauto-replica（改由 vendor 提供）', () => {
  const text = fs.readFileSync(path.join(root, 'bridge', 'requirements.txt'), 'utf8');
  assert.doesNotMatch(text, /^\s*wechatauto-replica\b/m, 'requirements.txt 还在装 wechatauto-replica');
  assert.match(text, /vendor\/wechatauto/, '要有一句指向 vendor 的说明');
  // 其余依赖必须精确锁定，不能 >= 浮动
  for (const line of text.split(/\r?\n/)) {
    if (!line || line.startsWith('#') || !line.trim()) continue;
    assert.match(line, /^[A-Za-z0-9_.\-]+==[0-9][0-9A-Za-z.\-]*$/, '依赖必须精确锁定：' + line);
  }
});

test('build-runtime.ps1 从 vendor/wechatauto 复制，且不再 pip download 它', () => {
  const text = fs.readFileSync(path.join(root, 'scripts', 'build-runtime.ps1'), 'utf8');
  assert.match(text, /vendor\\wechatauto/, '构建脚本要引用 vendor\\wechatauto');
  assert.match(text, /MANIFEST\.sha256/, '构建脚本要先校验 MANIFEST');
  assert.doesNotMatch(text, /\$Packages\s*=\s*@\([^)]*wechatauto-replica/, '$Packages 里不该再有 wechatauto-replica');
  assert.doesNotMatch(text, /pip download[^\r\n]*wechatauto/i, '不该再对这个包执行 pip download');
});

test('vendored .py 里没有任何网络地址（防上游塞遥测 / 版本检查）', () => {
  const hits = [];
  const walk = (d) => {
    for (const ent of fs.readdirSync(d, { withFileTypes: true })) {
      const full = path.join(d, ent.name);
      if (ent.isDirectory()) walk(full);
      else if (ent.name.endsWith('.py')) {
        const text = fs.readFileSync(full, 'utf8');
        if (/https?:\/\/|github\.com|pypi\.org/i.test(text)) {
          hits.push(path.relative(root, full));
        }
      }
    }
  };
  walk(pkg);
  assert.deepEqual(hits, [], 'vendored 源码里出现了网络地址：' + hits.join('、'));
});


test('升级 vendored 包时移除旧版本 dist-info，构建版本与源码一致', (t) => {
  const shell = process.platform === 'win32' ? 'powershell.exe' : 'pwsh';
  const shellEnv = { ...process.env };
  for (const key of Object.keys(shellEnv)) {
    if (key.toLowerCase() === 'psmodulepath') delete shellEnv[key];
  }
  const probe = spawnSync(shell, ['-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()'], { encoding: 'utf8', env: shellEnv });
  if (probe.error?.code === 'ENOENT') return t.skip('需要 PowerShell 验证实际构建复制逻辑');
  assert.equal(probe.status, 0, probe.stderr);

  const stage = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-vendor-upgrade-'));
  t.after(() => fs.rmSync(stage, { recursive: true, force: true }));
  fs.cpSync(vendor, path.join(stage, 'vendor'), { recursive: true });
  const sitePackages = path.join(stage, 'site-packages');
  const oldInfo = path.join(sitePackages, 'wechatauto_replica-0.0.0.dist-info');
  fs.mkdirSync(oldInfo, { recursive: true });
  fs.writeFileSync(path.join(oldInfo, 'METADATA'), 'Name: wechatauto-replica\nVersion: 0.0.0\n');
  const oldPackage = path.join(sitePackages, 'wechatauto');
  fs.mkdirSync(oldPackage);
  fs.writeFileSync(path.join(oldPackage, 'obsolete.py'), 'old package');
  const unrelated = path.join(sitePackages, 'unrelated-1.0.dist-info');
  fs.mkdirSync(unrelated);

  const script = fs.readFileSync(path.join(root, 'scripts', 'build-runtime.ps1'), 'utf8');
  const start = script.indexOf("Step '4.5/6 安装 vendored wechatauto'");
  const end = script.indexOf('# ---------------------------------------------------------------- 5.', start);
  assert.ok(start >= 0 && end > start, '找不到 vendored 安装段');
  const prelude = `
$ErrorActionPreference = 'Stop'
$root = $env:WHALE_VENDOR_TEST_ROOT
$sitePackages = Join-Path $root 'site-packages'
$vendorManifest = Join-Path $root 'vendor/MANIFEST.sha256'
function Step($text) {}
function Info($text) {}
function Fail($text) { throw $text }
function Test-Python { return '' }
$pythonExe = 'Test-Python'
$LASTEXITCODE = 0
`;
  const result = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-Command', prelude + script.slice(start, end)], {
    encoding: 'utf8',
    env: { ...shellEnv, WHALE_VENDOR_TEST_ROOT: stage, TEMP: stage, TMP: stage },
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.equal(fs.existsSync(oldInfo), false, '旧版本元数据不该留在 runtime');
  assert.equal(fs.existsSync(path.join(oldPackage, 'obsolete.py')), false, '旧源码文件不该留在 runtime');
  assert.equal(fs.existsSync(unrelated), true, '其他依赖不应受影响');
  assert.deepEqual(fs.readdirSync(sitePackages).filter(name => /^wechatauto_replica-.*\.dist-info$/.test(name)),
    ['wechatauto_replica-1.3.0.13.dist-info']);
  assert.equal(fs.readFileSync(path.join(oldPackage, '__init__.py'), 'utf8'),
    fs.readFileSync(path.join(pkg, '__init__.py'), 'utf8'));
  assert.equal(fs.existsSync(path.join(oldPackage, 'dist-info')), false, '元数据只放 site-packages 顶层');
});
