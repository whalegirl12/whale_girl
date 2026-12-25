'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

test('FFmpeg 9.1 源码锁固定官方版本、长度、哈希和清华镜像', () => {
  const lock = JSON.parse(read('scripts/ffmpeg/source.lock.json'));
  assert.equal(lock.version, '9.1');
  assert.equal(lock.archive, 'ffmpeg-9.1.tar.xz');
  assert.equal(lock.official_url, 'https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz');
  assert.equal(lock.size, 12557532);
  assert.equal(lock.sha256, '1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433');
  assert.match(lock.mirrors[0], /^https:\/\/mirrors\.tuna\.tsinghua\.edu\.cn\//);
  assert.equal(lock.license, 'LGPL-2.1-or-later');
});

test('NOTICE 记录 FFmpeg 9.1 来源、参数并随包携带 LGPL 2.1 原文', () => {
  const notice = read('docs/NOTICE.md');
  const license = read('docs/licenses/FFmpeg-LGPL-2.1.txt');
  assert.match(notice, /FFmpeg 9\.1/);
  assert.match(notice, /1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433/);
  const profile = read('scripts/ffmpeg/prepare.sh').split('PROFILE=(')[1].split(')')[0].trim().split(/\s+/);
  assert.ok(profile.includes('--disable-everything') && profile.includes('--disable-network'));
  assert.ok(profile.includes('--disable-gpl') && !profile.includes('--disable-postproc'));
  assert.ok(notice.replace(/\r/g, '').includes(profile.join('\n')));
  assert.match(notice, /FFmpeg-LGPL-2\.1\.txt/);
  assert.match(license, /GNU LESSER GENERAL PUBLIC LICENSE/);
  assert.match(license, /Version 2\.1, February 1999/);
  assert.match(license, /END OF TERMS AND CONDITIONS/);
});

test('下载器固定使用 32 路 Range，并校验每个分片与最终哈希', () => {
  const script = read('scripts/ffmpeg/fetch_source.py');
  assert.match(script, /DEFAULT_JOBS = 32/);
  assert.match(script, /Range.*bytes=/);
  assert.match(script, /status != 206/);
  assert.match(script, /Content-Range/);
  assert.match(script, /sha256\(data\)/);
});

test('运行时不再安装或回退到 imageio-ffmpeg wheel', () => {
  assert.doesNotMatch(read('bridge/requirements.txt'), /imageio-ffmpeg/i);
  const builder = read('scripts/build-runtime.ps1');
  assert.match(builder, /\[string\]\$FFmpegExe/);
  assert.doesNotMatch(builder, /imageio-ffmpeg==/);
  assert.match(builder, /runtime\\ffmpeg\\bin\\ffmpeg\.exe/);
  assert.match(builder, /Assert-FFmpegBinary/);
  assert.match(builder, /Length -gt 20MB/);
  assert.ok(builder.indexOf('verify_runtime.py') > 0 &&
    builder.indexOf('verify_runtime.py') < builder.indexOf('Copy-Item -LiteralPath $ffmpegArtifact'));
  assert.match(builder, /ffmpeg\s*=\s*\[ordered\]@/);
  assert.match(builder, /imageio_ffmpeg-\*\.dist-info/);

  const cleanup = builder.indexOf("Remove-LegacyImageio", builder.indexOf('$cachedFfmpegOk ='));
  assert.ok(cleanup >= 0 && cleanup < builder.indexOf('命中缓存），跳过构建'));
  const runtime = read('bridge/ffmpeg_runtime.py');
  assert.doesNotMatch(runtime, /from imageio_ffmpeg/);
  assert.doesNotMatch(runtime, /imageio_ffmpeg\/binaries/);
});

test('安装器在覆盖升级时清理旧 imageio 文件并校验随包 FFmpeg', () => {
  const installer = read('installer/whale.iss');
  assert.match(installer, /runtime\\python\\Lib\\site-packages\\imageio_ffmpeg"/);
  assert.match(installer, /RemoveLegacyImageioFFmpeg/);
  assert.match(installer, /imageio_ffmpeg-\*\.dist-info/);
  assert.match(installer, /Dir \+ 'ffmpeg\\bin\\ffmpeg\.exe'/);
  assert.match(installer, /GetSHA256OfFile\("\.\.\\runtime\\ffmpeg\\bin\\ffmpeg\.exe"\)/);
});

test('完整包覆盖时清除旧 OpenCV 和 WinSDK，精简包保留 cv2 兼容层', () => {
  const section = read('installer/whale.iss').split('[InstallDelete]')[1].split('[Files]')[0];
  const ci = read('.github/workflows/installer.yml');
  for (const entry of ['cv2', 'opencv_python-5.0.0.93.dist-info', 'winsdk', 'winsdk-1.0.0b10.dist-info']) {
    const name = 'site-packages\\' + entry + '"';
    assert.ok(section.includes(name));
    assert.ok(!section.replace(/#ifndef Slim[^]*?#endif/g, '').includes(name));
  }
  for (const file of ['cv2\\cv2.pyd', 'winsdk\\__init__.py', 'opencv_python-5.0.0.93.dist-info\\METADATA']) {
    assert.ok(ci.includes('site-packages\\' + file));
  }
  assert.ok(ci.includes('Test-Path "$site\\cv2\\__init__.py"'));
});

test('安装包直接复用仓库 Node、Python 和 FFmpeg，不下载或重建运行库', () => {
  const ffmpeg = read('.github/workflows/ffmpeg.yml');
  assert.match(ffmpeg, /fetch_source\.py --output-dir/);
  assert.match(ffmpeg, /build_windows\.sh/);
  assert.match(ffmpeg, /verify_windows_exe\.py/);
  assert.match(ffmpeg, /verify_runtime\.py/);
  assert.match(ffmpeg, /runs-on: ubuntu-24\.04/);
  assert.match(ffmpeg, /runs-on: windows-2022/);

  const installer = read('.github/workflows/installer.yml');
  assert.doesNotMatch(installer, /uses: \.\/\.github\/workflows\/ffmpeg\.yml/);
  assert.doesNotMatch(installer, /actions\/(?:download-artifact|setup-node|setup-python)@/);
  assert.doesNotMatch(installer, /scripts\/build-runtime\.ps1/);
  assert.match(installer, /runtime\/node\.exe scripts\/runtime-integrity\.js/);
  assert.match(installer, /needs: \[version-gate\]/);
  assert.match(installer, /runtime[\\/]ffmpeg/);
  const signing = installer.indexOf('id: upload-unsigned-setup');
  assert.match(installer.slice(0, signing), /Length -gt 90MB/);
  assert.match(installer.slice(signing), /Length -gt 90MB/);
  assert.doesNotMatch(installer, /imageio_ffmpeg\.get_ffmpeg_exe/);
  assert.match(installer, /verify_runtime\.py/);

  const tests = read('.github/workflows/tests.yml');
  assert.doesNotMatch(tests, /uses: \.\/\.github\/workflows\/ffmpeg\.yml/);
  for (const job of ['verify-native', 'verify-windows']) {
    assert.ok(ffmpeg.replace(/\r\n/g, '\n').includes(`  ${job}:\n    if: github.event_name == 'workflow_dispatch'`));
  }
  assert.match(tests, /needs: \[checks\]/);
});

test('原生组件在 Linux、Docker 与 macOS 使用相同构建参数，保留系统语音工具', () => {
  for (const script of ['build_windows.sh', 'build_native.sh']) {
    assert.match(read('scripts/ffmpeg/' + script), /source .*prepare\.sh/);
    assert.match(read('scripts/ffmpeg/' + script), /\$\{PROFILE\[@\]\}/);
  }
  assert.match(read('.github/workflows/ffmpeg.yml'), /ubuntu-24\.04, macos-15/);
  assert.match(read('.github/workflows/linux.yml'), /build_native\.sh --fetch runtime\/ffmpeg\/bin/);
  const pair = read('installer/linux/archive-pair.sh');
  assert.ok(pair.indexOf('install -D -m 0755') >= 0 &&
    pair.indexOf('install -D -m 0755') < pair.indexOf('archive "$name-slim.tar.gz"'));
  for (const edition of ['browser', 'headless']) {
    const docker = read('installer/linux/docker/Dockerfile.' + edition);
    assert.match(docker, /build_native\.sh --fetch \/out/);
    assert.match(docker, /COPY --from=whale_ffmpeg \/out\/ffmpeg \.\/runtime\/ffmpeg\/bin\/ffmpeg/);
    assert.match(docker, /pulseaudio ffmpeg /);
  }
  assert.match(read('installer/linux/docker/build-release.sh'), /ffprobe -version/);
});
