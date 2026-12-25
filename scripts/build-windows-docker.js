'use strict';
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const crypto = require('node:crypto');
const { execFileSync } = require('node:child_process');
const { plan } = require('./package-payload');
const root = path.resolve(__dirname, '..');
const sha = data => crypto.createHash('sha256').update(data).digest('hex');

function build(output) {
  output = path.resolve(output);
  if (fs.existsSync(output)) throw new Error('Output exists; choose a new filename.');
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-online-'));
  const assets = [];
  // Published asset snapshot, independent of mutable branches or checkout depth.
  const base = 'f7ba97c86c69831bcea3188941d3a2fdba7b17bb';
  const write = (file, data) => {
    const target = path.join(tmp, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, data);
  };
  const copy = (file, target = file) => write(target, fs.readFileSync(path.join(root, file)));
  try {
    for (const item of plan('docker')) {
      if (/^assets\/stickers\/.*\.(png|gif|jpe?g|webp)$/.test(item.source)) {
        // Assets stay online, pinned to a published commit and the local hash.
        const digest = sha(fs.readFileSync(path.join(root, item.source)));
        assets.push({ path: item.target, sha256: digest,
          url: `https://raw.githubusercontent.com/Muzi0336/whale_girl/${base}/${item.source.split('/').map(encodeURIComponent).join('/')}` });
      } else copy(item.source, 'source/payload/' + item.target);
    }
    for (const dir of ['scripts/ffmpeg', 'tests/fixtures/ffmpeg']) {
      for (const name of fs.readdirSync(path.join(root, dir))) {
        if (fs.statSync(path.join(root, dir, name)).isFile()) copy(`${dir}/${name}`, `source/${dir}/${name}`);
      }
    }
    copy('vendor/wechatauto/media.py', 'source/vendor/wechatauto/media.py');
    copy('installer/linux/docker/wechat-appex-wrapper', 'source/installer/linux/docker/wechat-appex-wrapper');
    write('source/assets.json', JSON.stringify(assets));
    copy('installer/linux/docker/download-assets.js', 'source/download-assets.js');
    let dockerfile = fs.readFileSync(path.join(root, 'installer/linux/docker/Dockerfile.browser'), 'utf8').replace(/\r\n/g, '\n');
    const compose = fs.readFileSync(path.join(root, 'installer/linux/docker/docker-compose.browser.yml'), 'utf8');
    const debUrl = compose.match(/WECHAT_DEB_URL:-([^}]+)/)[1];
    const debHash = compose.match(/WECHAT_DEB_SHA256:-([^}]+)/)[1];
    dockerfile = dockerfile.replace(/COPY \. \.\nRUN node scripts\/package-payload.js stage docker \/payload \/source \\\n    && node scripts\/platform-version.js docker --stage \/payload\/package.json/,
      'COPY payload/ /payload/\nCOPY assets.json download-assets.js ./\nRUN NODE_USE_ENV_PROXY=1 node download-assets.js /payload && node /payload/scripts/platform-version.js docker --stage /payload/package.json');
    if (dockerfile.includes('COPY . .')) throw new Error('Dockerfile payload stage has changed; review the online recipe.');
    dockerfile = dockerfile.replace(/ARG WECHAT_DEB_URL\r?\n/, `ARG WECHAT_DEB_URL=${debUrl}\n`)
      .replace(/ARG WECHAT_DEB_SHA256\r?\n/, `ARG WECHAT_DEB_SHA256=${debHash}\n`);
    write('source/Dockerfile', dockerfile);
    for (const file of ['windows-install.cmd', 'windows-install.ps1', 'windows-start.cmd', 'windows-start.ps1', 'windows-docker.ps1']) copy('installer/linux/docker/' + file, file);
    write('compose.yaml', 'name: whale-windows\n' + compose.replace(/    build:[\s\S]*?    image: [^\n]*/, '    image: ${WHALE_IMAGE}'));
    const files = [];
    function walk(dir, prefix = '') {
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const file = prefix + entry.name;
        if (entry.isDirectory()) walk(path.join(dir, entry.name), file + '/');
        else files.push({ path: file, sha256: sha(fs.readFileSync(path.join(dir, entry.name))) });
      }
    }
    walk(tmp);
    const id = sha(JSON.stringify(files)).slice(0,16);
    write('bundle.json', JSON.stringify({ image: 'whale-girl:windows-' + id, files }, null, 2));
    write('README.txt', '鲸鲸 Windows Docker 在线安装包\r\n1. 解压全部文件，双击 windows-install.cmd。首次需要联网下载 Docker Desktop 和镜像依赖。\r\n2. 按 Docker Desktop 提示完成初始化，然后再次运行安装命令。\r\n3. 安装完成后双击 windows-start.cmd，命令行显示状态、管理入口及本次配对密钥。\r\n4. 微信可能要求扫码或手机确认；自动点击登录不代替手机确认。\r\n5. 数据保存在 Docker 命名卷中，不要执行 down --volumes。\r\nZIP 小于 5 MB，安装时的下载量和磁盘占用不受此限制。\r\n');
    fs.mkdirSync(path.dirname(output), { recursive: true });
    // Use Python's standard ZIP writer on every build host (GNU tar's -a
    // does not reliably select ZIP format when the output suffix is .zip).
    execFileSync('python', ['-c', 'import os,sys,zipfile; root,out=sys.argv[1:]; z=zipfile.ZipFile(out,"w",zipfile.ZIP_DEFLATED,compresslevel=9); [(z.write(os.path.join(dp,n),os.path.relpath(os.path.join(dp,n),root))) for dp,_,ns in os.walk(root) for n in ns]; z.close()', tmp, output]);
    const bytes = fs.statSync(output).size;
    if (bytes > 5_000_000) { fs.unlinkSync(output); throw new Error('ZIP exceeds 5 MB.'); }
    return { output, bytes, sha256: sha(fs.readFileSync(output)) };
  } finally { fs.rmSync(tmp, { recursive: true, force: true }); }
}
module.exports = { build };
if (require.main === module) console.log(JSON.stringify(build(process.argv[2])));
