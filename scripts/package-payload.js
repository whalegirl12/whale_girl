'use strict';

const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const desktopDocuments = [
  '插件下载指南.md', '插件免责声明.md', '插件作者入门.md', '插件市场规范.md',
  '插件安全检测.md', '表情包制作与分享.md', '人设打包与分享.md', '只读Agent插件工具.md',
];
const profiles = {
  windows: desktopDocuments,
  'linux-desktop': [...desktopDocuments, 'linux-deployment.md', '架构总览.md'],
  'linux-server': ['linux-deployment.md', '架构总览.md'],
  docker: ['linux-deployment.md', '架构总览.md'],
};
const commonScripts = [
  'migrate-memory.js', 'migrate/import-4.0.js', 'migrate/archive.js', 'migrate/upgrade-maintenance.js',
  'check-platform-update.js', 'platform-releases.js', 'platform-version.js', 'version-policy.js',
];
function documents(profile) {
  if (!Object.hasOwn(profiles, profile)) throw new Error('未知安装包类型：' + profile);
  return ['NOTICE.md', 'PRIVACY.md', ...profiles[profile]].map(file => 'docs/' + file);
}
function files(root) {
  if (!fs.existsSync(root)) throw new Error('缺少打包输入：' + root);
  const result = [];
  function walk(dir, prefix) {
    for (const item of fs.readdirSync(dir, { withFileTypes: true })) {
      if (item.isSymbolicLink()) throw new Error('打包输入不接受符号链接：' + path.join(dir, item.name));
      if (['__pycache__', 'node_modules', '.git'].includes(item.name)) continue;
      const relative = prefix + item.name;
      if (item.isDirectory()) walk(path.join(dir, item.name), relative + '/');
      else result.push(relative);
    }
  }
  walk(root, '');
  return result.sort();
}
function plan(profile, root = ROOT) {
  const result = documents(profile).map(file => ({ source: file, target: file }));
  const add = (source, target = source) => result.push({ source, target });
  add('LICENSE', profile === 'windows' ? 'docs/LICENSE' : 'LICENSE');
  if (profile === 'windows') return result;
  for (const file of ['server.js', 'package.json', 'config/config.example.json', 'config/plugin-contract.json',
    'assets/abbrev.txt', 'assets/slang.txt']) add(file);
  function tree(dir, accept) {
    for (const file of files(path.join(root, dir))) if (accept(file)) add(dir + '/' + file);
  }
  tree('src', file => /\.(js|json)$/.test(file));
  add('bridge/ffmpeg_runtime.py');
  tree('bridge_linux', file => file.endsWith('.py'));
  for (const file of [
    'bin/whale-linux', 'bin/whale-linux-service.in', 'openbox/rc.xml',
    'systemd/whale-girl.service.in', 'systemd/whale-girl-user.service.in',
    'systemd/whale-girl.socket', 'scripts/plugin-manager.js',
  ]) add('linux/' + file);
  tree('assets/personas', file => file.endsWith('.json') && !['persona-fight.json', 'persona-tieba.json'].includes(file));
  add('assets/stickers/manifest.json');
  const presets = JSON.parse(fs.readFileSync(path.join(root, 'assets/stickers/manifest.json'), 'utf8'));
  for (const item of presets.files) {
    if (!/^[^/\\.]+\/whale-[a-f0-9]{16}\.(png|gif|jpe?g|webp)$/.test(item.file)) throw new Error('非法预设路径');
    add('assets/stickers/' + item.file);
  }
  for (const file of commonScripts) add('scripts/' + file);
  const platform = profile === 'docker' ? 'docker' : 'linux';
  add('scripts/versions/' + platform + '.json');
  for (const file of ['server.js', 'launcher-control.js', 'desktop-proxy.js', 'linux-adapter.js']) add('tools/remote-console/' + file);
  tree('tools/remote-console/public', file => /\.(html|js|css|png|webmanifest)$/.test(file));
  tree('installer/linux/selkies', file => file.endsWith('.sh'));
  if (profile === 'docker') {
    for (const file of ['entrypoint.sh', 'healthcheck.sh']) add('installer/linux/docker/' + file);
  } else {
    tree('installer/linux/server', file => file.endsWith('.sh'));
    if (profile === 'linux-desktop') {
      tree('installer/linux/desktop', file => file.endsWith('.sh'));
      for (const file of ['local-stickers.cjs', 'diagnostic-report.cjs']) add('launcher_flutter/scripts/' + file);
    }
  }
  return result;
}
function overlap(a, b) {
  const relative = path.relative(a, b);
  return relative === '' || relative !== '..' && !relative.startsWith('..' + path.sep) && !path.isAbsolute(relative);
}
function stage(profile, destination, source = ROOT) {
  const root = fs.realpathSync(source);
  const target = path.resolve(destination);
  // 新建独立暂存目录，拒绝覆盖源码、旧 stage 或用户目录。
  if (overlap(root, target) || overlap(target, root)) throw new Error('源码与暂存目录不可重叠');
  if (fs.existsSync(target)) throw new Error('暂存目录必须不存在：' + target);
  const entries = plan(profile, root);
  for (const item of entries) {
    const from = path.join(root, item.source);
    if (fs.lstatSync(from).isSymbolicLink() || !overlap(root, fs.realpathSync(from)) || !fs.statSync(from).isFile()) {
      throw new Error('打包文件链接越界或无效：' + item.source);
    }
  }
  fs.mkdirSync(target, { recursive: true });
  for (const item of entries) {
    const to = path.join(target, item.target);
    fs.mkdirSync(path.dirname(to), { recursive: true });
    fs.copyFileSync(path.join(root, item.source), to);
    fs.chmodSync(to, fs.statSync(path.join(root, item.source)).mode);
  }
  verifyDocuments(profile, target);
  return { profile, files: entries.length, documents: documents(profile).length };
}
function verifyDocuments(profile, root) {
  const expected = documents(profile).map(file => file.slice(5));
  if (profile === 'windows') expected.push('LICENSE');
  const actual = files(path.join(root, 'docs'));
  if (JSON.stringify(actual.sort()) !== JSON.stringify(expected.sort())) throw new Error('安装包文档与白名单不一致：' + actual.join(', '));
  return { profile, documents: actual.length };
}
module.exports = { documents, plan, stage, verifyDocuments };
if (require.main === module) {
  try {
    const [command, profile, target, source] = process.argv.slice(2);
    if (command === 'stage') console.log(JSON.stringify(stage(profile, target, source)));
    else if (command === 'verify-docs') console.log(JSON.stringify(verifyDocuments(profile, target)));
    else throw new Error('用法：package-payload.js stage|verify-docs <windows|linux-desktop|linux-server|docker> <目录> [源码目录]');
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}
