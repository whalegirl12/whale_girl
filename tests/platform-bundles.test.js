'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
const { packageNames, platformFeeds, imageReferences } = require('../scripts/platform-releases');
const { resolvePlatform } = require('../scripts/platform-version');
const { selectUpdate } = require('../scripts/check-platform-update');
const { report } = require('../scripts/package-report');
const { build } = require('../scripts/build-docker-bundles');

const digest = 'a'.repeat(64);
const refs = version => Object.fromEntries(['browser', 'headless'].map(edition =>
  [edition, 'ghcr.io/whalegirl12/whale_girl:' + edition + '-' + version + '@sha256:' + digest]));
function release(platform, version, slim = true, desktop = false) {
  const names = packageNames(platform, version, desktop);
  const files = [names.full];
  if (slim) files.push(names.slim);
  if (platform === 'windows') files.push('SHA256SUMS.txt', 'release-manifest.json');
  return { tag_name: platform + '-v' + version, published_at: '2026-01-01', images: refs(version),
    assets: files.map(name => ({ name, size: 123, digest: 'sha256:' + digest })) };
}

test('五端分别选正式版，支持单包、双包及独立 Linux 桌面附件', () => {
  const systems = ['windows','linux','docker','macos','android'];
  const items = systems.map((p,i) => release(p, '1.0.' + i, i < 3));
  items.push(release('linux','1.1.0',true,true), { ...release('windows','9.9.9'), prerelease: true });
  const feeds = platformFeeds(items);
  systems.forEach((p,i) => {
    assert.equal(feeds[p].latest,'1.0.' + i);
    assert.equal(feeds[p].packages.full.sha256,digest);
    assert.equal(!!feeds[p].packages.slim,i < 3);
    assert.equal(platformFeeds([release(p,'1.2.3')])[p].packages.slim.bytes,123);
  });
  assert.equal(platformFeeds(items,{desktop:true}).linux.latest,'1.1.0');
  for (const edition of ['browser','headless']) {
    const result = selectUpdate('docker','0.1.0',feeds.docker,'24','server-' + edition);
    assert.equal(result.image,refs('1.0.2')[edition]);
    assert.match(result.download,/-slim\.tar\.gz$/);
  }
  assert.equal(imageReferences('1.0.2',refs('1.0.3')),null);
  assert.doesNotMatch(selectUpdate('docker','0.1.0',feeds.docker,'24','unknown').download,/-slim/);
  assert.doesNotMatch(selectUpdate('linux','0.1.0',feeds.linux,'21').download,/-slim/);
  assert.match(selectUpdate('linux','0.1.0',feeds.linux,'22').download,/-slim/);
});

function temp(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(),'whale-pair-'));
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  return dir;
}
test('实际字节和摘要写入清单，只报告大小不设体积门槛', t => {
  const dir = temp(t);
  const names = packageNames('docker',resolvePlatform('docker').version);
  fs.writeFileSync(path.join(dir,names.full),'abc');
  assert.throws(() => report('docker',dir), /ENOENT/);
  fs.writeFileSync(path.join(dir,names.slim),'abcd');
  const {docker} = report('docker',dir);
  assert.equal(docker.full.bytes,3);
  assert.equal(docker.slim.bytes,4);
  assert.equal(docker.full.sha256,require('node:crypto').createHash('sha256').update('abc').digest('hex'));
  assert.ok(fs.readFileSync(path.join(dir,'SHA256SUMS.txt'),'utf8').includes(docker.slim.sha256));
});

test('跨平台报告只记录体积，Windows 完整包单独执行 90 MiB 上限', () => {
  const workflow = fs.readFileSync(path.join(__dirname, '../.github/workflows/installer.yml'), 'utf8');
  const reporter = fs.readFileSync(path.join(__dirname, '../scripts/package-report.js'), 'utf8');
  assert.match(workflow, /if \(\$setup\.Length -gt 90MB\) \{ throw/);
  assert.doesNotMatch(workflow, /Length\s+-lt\s+100MB|产物可疑|精简包未减小/);
  assert.doesNotMatch(reporter, /135\s*\*\s*1048576|完整包超出 135 MiB/);
});

test('仅正式上游 Docker 标签允许发布', () => {
  const workflow = fs.readFileSync(path.join(__dirname,'../.github/workflows/linux.yml'),'utf8');
  assert.match(workflow,/PUBLISH_IMAGES: .*'push'.*'whalegirl12\/whale_girl'.*'refs\/tags\/docker-v'/);
  assert.throws(() => build('unused',{}), /缺少正式镜像摘要/);
});

test('在线双包不带镜像和项目源码，精简升级保留原 Compose', {skip:process.platform !== 'linux'}, t => {
  const dir = temp(t);
  const version = resolvePlatform('docker').version;
  build(dir,refs(version));
  for (const [kind,name] of Object.entries(packageNames('docker',version))) {
    const file = path.join(dir,name);
    const list = execFileSync('tar',['tzf',file],{encoding:'utf8'});
    assert.doesNotMatch(list,/\/(src|runtime|node|python|server\.js|.*\.deb|.*\.tar)\b/);
    assert.equal(list.includes('/compose.yaml'),kind === 'full');
    assert.match(list,/docker-update\.sh/);
    assert.equal(fs.readFileSync(file)[8],2);
  }
});
