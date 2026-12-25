'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const cmake = read('launcher_flutter/windows/CMakeLists.txt');
const mainCpp = read('launcher_flutter/windows/runner/main.cpp');
const runnerRc = read('launcher_flutter/windows/runner/Runner.rc');
const platform = read('launcher_flutter/lib/platform/launcher_platform.dart');
const voice = read('launcher_flutter/lib/platform/voice_host.dart');
const iss = read('installer/whale.iss');
const workflow = read('.github/workflows/installer.yml');
const buildScript = read('launcher_flutter/scripts/build-windows.ps1');
const voiceHostPython = read('bridge/voice_host.py');
const voiceWorkerPython = read('bridge/voice_worker.py');
const voiceReplyPython = read('bridge/voice_reply.py');
const coverAudioPython = read('bridge/cover_audio.py');
const releaseScript = read('scripts/build-release.ps1');
const buildWorkflow = read('.github/workflows/build.yml');
const payload = read('scripts/package-payload.js');

function section(text, name) {
  const start = text.search(new RegExp(`^\\[${name}\\]\\r?$`, 'm'));
  assert.ok(start >= 0, `missing [${name}]`);
  const rest = text.slice(start + name.length + 2);
  const end = rest.search(/\r?\n\[/);
  return end >= 0 ? rest.slice(0, end) : rest;
}

test('Windows skips the window_manager native composition override', () => {
  const entry = read('launcher_flutter/lib/main.dart');
  assert.match(entry, /backgroundColor:\s*Platform\.isWindows\s*\?\s*null\s*:\s*Colors\.transparent/);
  assert.doesNotMatch(entry, /windowManager\.setBackgroundColor\(/);
});

test('Flutter Windows entry keeps the WhaleLauncher.exe name', () => {
  assert.match(cmake, /^set\(BINARY_NAME "WhaleLauncher"\)$/m);
  assert.match(mainCpp, /window\.Create\(L"鲸鲸"/);
  assert.match(runnerRc, /VALUE "OriginalFilename", "WhaleLauncher\.exe"/);
  assert.match(runnerRc, /VALUE "ProductName", "鲸鲸"/);
  assert.match(runnerRc, /VALUE "CompanyName", "com\.whalegirl"/);
});

test('Flutter resources use launcher_runtime and voice uses bundled Python', () => {
  assert.match(cmake, /set\(INSTALL_BUNDLE_RUNTIME_DIR "\$\{CMAKE_INSTALL_PREFIX\}\/launcher_runtime"\)/);
  assert.match(cmake, /FLUTTER_ICU_DATA_FILE.*INSTALL_BUNDLE_RUNTIME_DIR/);
  assert.match(cmake, /FLUTTER_ASSET_DIR_NAME[\s\S]*INSTALL_BUNDLE_RUNTIME_DIR/);
  assert.match(cmake, /AOT_LIBRARY.*INSTALL_BUNDLE_RUNTIME_DIR/);
  assert.doesNotMatch(cmake, /VOICE_DOTNET_EXECUTABLE|voice_host\.csproj|voice_host_adapter/);
  assert.match(mainCpp, /DartProject project\(L"launcher_runtime"\)/);
  assert.match(voice, /'runtime', 'python', 'python\.exe'/);
  assert.match(voice, /'bridge', 'voice_host\.py'/);
  assert.doesNotMatch(cmake, /INSTALL_BUNDLE_DATA_DIR/);
  assert.match(voiceHostPython, /def run\(root: str, request: dict\)/);
  assert.match(voiceWorkerPython, /def run\(root: str, path_text: str\)/);
  assert.doesNotMatch(voiceReplyPython, /WhaleLauncher\.exe/);
  assert.doesNotMatch(coverAudioPython, /WhaleLauncher\.exe/);
  assert.match(voiceReplyPython, /voice_worker\.py/);
  assert.match(coverAudioPython, /voice_worker\.py/);
  assert.equal(fs.existsSync(path.join(root, 'launcher_flutter/platform/windows/voice_host/Program.cs')), false);
  assert.equal(fs.existsSync(path.join(root, 'launcher_flutter/platform/windows/voice_host/voice_host.csproj')), false);
});

test('installer packages the Flutter entry, DLLs and isolated runtime', () => {
  const files = section(iss, 'Files');
  assert.match(files, /launcher_flutter\\build\\windows\\x64\\runner\\Release\\WhaleLauncher\.exe/);
  assert.match(files, /Release\\\*\.dll"; DestDir: "\{app\}"/);
  assert.match(files, /Release\\launcher_runtime\\\*"; DestDir: "\{app\}\\launcher_runtime"/);
  assert.match(files, /launcher_flutter\\scripts\\diagnostic-report\.cjs/);
  assert.match(files, /tools\\remote-console\\desktop-proxy\.js/);
  assert.match(files, /tools\\remote-console\\linux-adapter\.js/);
  assert.match(files, /Source: "\{#DocsDir\}\\\*"; DestDir: "\{app\}\\docs"/);
  assert.doesNotMatch(files, /Source: "\.\.\\docs\\\*"/);
  assert.match(workflow, /package-payload\.js stage windows/);
  assert.match(workflow, /package-payload\.js verify-docs windows/);
  assert.doesNotMatch(files, /launcher\\publish\\WhaleLauncher\.exe/);
  assert.match(files, /dotnet\\\*/);

  const del = section(iss, 'InstallDelete');
  assert.match(del, /Name: "\{app\}\\docs"/);
  assert.match(del, /Name: "\{app\}\\launcher_runtime"/);
  assert.match(del, /Name: "\{app\}\\runtime\\dotnet"/);
  for (const stale of ['data\\flutter_assets', 'data\\icudtl.dat', 'data\\app.so']) {
    assert.ok(del.includes(stale), `old Flutter runtime is not cleaned: ${stale}`);
  }
  assert.doesNotMatch(del, /Name: "\{app\}\\data"/, 'must not delete the user data directory');
  assert.match(iss, /Type: filesandordirs; Name: "\{app\}\\data\\media-cache"/);
  assert.match(iss, /Type: filesandordirs; Name: "\{app\}\\launcher_runtime"/);
});

test('Linux archive and Docker image stages use the platform payload allowlist', () => {
  for (const profile of ['linux-desktop', 'linux-server', 'docker']) {
    assert.ok(payload.includes(`'${profile}'`), profile);
  }
  for (const file of ['installer/linux/build-server-package.sh', 'installer/linux/build-desktop-package.sh']) {
    assert.match(read(file), /package-payload\.js" stage linux-/);
    assert.doesNotMatch(read(file), /for entry in package\.json server\.js src bridge/);
  }
  for (const file of ['installer/linux/docker/Dockerfile.browser', 'installer/linux/docker/Dockerfile.headless']) {
    const text = read(file);
    assert.match(text, /package-payload\.js stage docker/);
    assert.match(text, /COPY --from=whale_payload \/payload\/ \.\//);
    assert.doesNotMatch(text, /COPY docs \.\/docs\//);
  }
});

test('launcher resolves the installation root from the executable shortcut target', () => {
  assert.match(platform, /Platform\.resolvedExecutable/);
  assert.match(platform, /\.whale-installed\.json/);
  assert.match(platform, /'launcher_flutter'/);
});

test('installer CI builds and signs the Flutter executable before Inno', () => {
  const flutterBuild = workflow.indexOf('构建 Flutter 启动器');
  const signLauncher = workflow.indexOf('签启动器（SignPath）');
  const compile = workflow.indexOf('- name: 编译安装包');
  assert.ok(flutterBuild > 0 && flutterBuild < signLauncher && signLauncher < compile);
  assert.match(workflow, /setup-windows-ci\.ps1 -Version \$env:FLUTTER_VERSION/);
  const sdk = read('launcher_flutter/scripts/setup-windows-ci.ps1');
  assert.match(sdk, /https:\/\/storage\.googleapis\.com\/flutter_infra_release\/releases/);
  assert.match(sdk, /\$base\/releases_windows\.json/);
  assert.ok(sdk.indexOf('Get-FileHash') >= 0 && sdk.indexOf('Get-FileHash') < sdk.indexOf('& $sevenZip x'));
  assert.match(workflow, /!inputs\.cold_launcher && steps\.launcher\.outputs\.cache-hit/);
  assert.match(workflow, /build-windows\.ps1 -Version \$env:version/);
  assert.match(workflow, /Copy-Item \.\\WhaleLauncher\.exe \(Join-Path \$release 'WhaleLauncher\.exe'\)/);
  for (const required of [
    'flutter_windows.dll',
    'launcher_runtime\\icudtl.dat',
    'launcher_runtime\\app.so',
    'launcher_runtime\\flutter_assets\\AssetManifest.bin'
  ]) {
    assert.ok(workflow.includes(required), `CI does not verify ${required}`);
  }
  assert.doesNotMatch(workflow, /dotnet publish launcher\/WhaleLauncher\.csproj/);
});

test('manual Windows build archives the Flutter runner Release bundle', () => {
  assert.match(buildWorkflow, /FLUTTER_VERSION/);
  assert.match(buildWorkflow, /setup-windows-ci\.ps1 -Version \$env:FLUTTER_VERSION/);
  assert.match(buildWorkflow, /build-windows\.ps1[\s\S]{0,200}-Version \$env:version[\s\S]{0,100}-Flutter \$env:FLUTTER_BIN/);
  const upload = buildWorkflow.slice(buildWorkflow.indexOf('uses: actions/upload-artifact@v4'));
  assert.ok(upload.includes('launcher_flutter/build/windows/x64/runner/Release'),
    'CI must upload the complete Flutter runner Release directory');
  assert.doesNotMatch(buildWorkflow, /actions\/setup-dotnet@v4/);
  assert.doesNotMatch(buildWorkflow, /dotnet publish/);
  assert.doesNotMatch(buildWorkflow, /launcher[\\/]WhaleLauncher\.csproj/);
});

test('Windows build script injects the release version and validates the bundle', () => {
  assert.match(buildScript, /version: \$Version/);
  assert.match(buildScript, /@\('build', 'windows', '--release', '--no-tree-shake-icons'\)/);
  assert.match(buildScript, /WhaleLauncher\.exe ProductVersion/);
  assert.doesNotMatch(buildScript, /voice_host/);
  assert.match(buildScript, /finally/);
  assert.match(buildScript, /WriteAllText\(\$pubspec, \$original/);
});

test('local release packaging stages Flutter instead of the WPF fallback', () => {
  assert.match(releaseScript, /launcher_flutter\\build\\windows\\x64\\runner\\Release/);
  assert.match(releaseScript, /launcher_runtime/);
  assert.doesNotMatch(releaseScript, /launcher\\publish\\WhaleLauncher\.exe/);
});

test('Flutter Linux packaging keeps its existing data bundle layout', () => {
  const linux = read('launcher_flutter/linux/CMakeLists.txt');
  assert.match(linux, /set\(INSTALL_BUNDLE_DATA_DIR "\$\{CMAKE_INSTALL_PREFIX\}\/data"\)/);
  assert.doesNotMatch(linux, /launcher_runtime/);
});

test('本机、PR 和发布的双包统一使用大字典固实压缩', () => {
  const setup = section(iss, 'Setup');
  assert.deepEqual(setup.match(/^(?:Compression|LZMA\w+)=.+$/gm),
    ['Compression=lzma2/ultra64', 'LZMADictionarySize=196608', 'LZMANumFastBytes=128']);
  assert.match(setup, /^SolidCompression=yes$/m);
  assert.doesNotMatch(iss + workflow, /FastBuild|lzma2\/fast/);
  assert.match(workflow, /@isccArgs '--define=Slim=1'/);
});

test('runtime 排除未使用的帮助文件和构建缓存，保留 Python 标准库、FFmpeg 和截图组件', () => {
  const files = section(iss, 'Files');
  const runtime = files.split(/^Source: /m).find((entry) => entry.startsWith('"..\\runtime\\*"'));
  const excludes = runtime.match(/Excludes: "([^"]+)"/)[1].split(',');
  assert.deepEqual(excludes.filter((item) => /python|win32|\.zip|\.pyd|\.chm/i.test(item)), [
    'python\\Lib\\site-packages\\PyWin32.chm',
  ]);
});

test('安装向导保留原目录并允许改装，静默部署沿用命令行路径', () => {
  assert.match(iss, /^UsePreviousAppDir=yes$/m);
  assert.match(iss, /^DisableDirPage=no$/m);
  assert.match(iss, /^AlwaysShowDirOnReadyPage=yes$/m);
  assert.ok(iss.includes('if WizardSilent or not IsWhaleDir(WizardDirValue) then Exit;'));
  assert.ok(iss.includes('InstallMode.SelectedValueIndex := 0;'));
  assert.ok(iss.includes('WizardForm.DirEdit.Text := PreviousDir;'));
  assert.ok(iss.includes('Result := InstallMode.SelectedValueIndex = 0;'));
  assert.ok(iss.includes('请选择其他文件夹'));
  assert.ok(iss.includes('不自动迁移'));
});

test('离线图库随包安装，完成页先启动鲸鲸且额外工具默认不选', () => {
  const scanner = 'launcher_flutter/scripts/local-stickers.cjs';
  assert.ok(platform.includes(scanner));
  assert.ok(section(iss, 'Files').replaceAll('\\', '/').includes(
    `Source: "../${scanner}"; DestDir: "{app}/launcher_flutter/scripts"`));
  const actions = section(iss, 'Run').split(/\r?\n/).filter(line => line.startsWith('Filename:'));
  assert.equal(actions.length, 3);
  assert.match(actions[0], /启动.*postinstall nowait skipifsilent runasoriginaluser/);
  for (const line of actions.slice(1)) assert.match(line, /skipifsilent unchecked/);
});
