<#
.SYNOPSIS
  一键构建 runtime\：node.exe + CPython 3.12 embeddable + 桥接依赖 + manifest.json

.DESCRIPTION
  仅在更新仓库运行库时联网准备一次，产物提交到 runtime/，安装包直接复用：

    runtime\node.exe        Node 内核
    runtime\python\         CPython 3.12 embeddable（已装好桥接依赖）
    runtime\ffmpeg\bin\     经校验的 FFmpeg 9.1（由 -FFmpegExe 传入）
    runtime\wheelhouse\     离线轮子（构建用，打进安装包前要排除）
    runtime\manifest.json   版本与文件指纹

  两个踩过的坑，写在这里免得重来：

  1. 别用 get-pip.py：它在 embeddable 上会空转（实测 3 分钟纯 CPU 不落盘）。
     改成「解包 pip wheel 进 site-packages」，几十秒搞定。
  2. 别让 embeddable 的 pip 直接联网：它的 TLS 握手要 33 秒（同一台机器 curl 是秒开），
     几十个请求下来看着就像卡死。改成「系统 pip 先把 wheel 全部抓到本地，
     再让 runtime 的 pip 用 --no-index 离线装」。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\build-runtime.ps1 -FFmpegExe artifacts\ffmpeg\ffmpeg.exe
  powershell -ExecutionPolicy Bypass -File scripts\build-runtime.ps1 -FFmpegExe artifacts\ffmpeg\ffmpeg.exe -Force
#>
param(
  [string]$PythonVersion = '3.12.10',
  [string]$PythonUrl = '',
  # wechatauto 不在这里：它由仓库 vendor/wechatauto 提供（见 vendor/README.md）。
  # 下面这些是 vendor dist-info 里 Requires-Dist 的全集 + 本项目直接 import 的依赖——
  # 以前靠 wechatauto-replica 的传递依赖带去，现在必须显式列出来，漏一个桥接就 import 失败。
  [string[]]$Packages = @(
    'psutil==7.2.2', 'pywin32==312', 'requests==2.34.2',
    'uiautomation==2.0.29', 'comtypes==1.4.17',
    'colorama==0.4.6', 'Pillow==13.0.0', 'pyperclip==1.11.0',
    'cryptography==50.0.2', 'numpy==2.5.5',
    'winrt-runtime==3.2.1', 'winrt-Windows.Media.Ocr==3.2.1',
    'winrt-Windows.Graphics.Imaging==3.2.1', 'winrt-Windows.Storage==3.2.1',
    'winrt-Windows.Storage.Streams==3.2.1',
    'winrt-Windows.Devices.Enumeration==3.2.1',
    'winrt-Windows.Media.Devices==3.2.1',
    'winrt-Windows.Foundation==3.2.1',
    'winrt-Windows.Foundation.Collections==3.2.1',
    'winrt-Windows.Media.Playback==3.2.1',
    'typing-extensions==4.15.0',
    'zstandard==0.25.0', 'pyautogui==0.9.54', 'silk-python==0.2.9'),
  [string]$FFmpegExe = '',
  [string]$Mirror = 'https://pypi.tuna.tsinghua.edu.cn/simple',
  [switch]$Force,
  [switch]$SkipNode
)

# 用 Continue 而不是 Stop：PowerShell 5.1 下原生命令往 stderr 写一行（比如 pywin32 的
# postinstall 在非管理员下报错）就会被当成终止错误，把整个构建打断。退出码我们自己判。
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$runtime = Join-Path $root 'runtime'
$pythonDir = Join-Path $runtime 'python'
$wheelhouse = Join-Path $runtime 'wheelhouse'
$sitePackages = Join-Path $pythonDir 'Lib\site-packages'
$pythonExe = Join-Path $pythonDir 'python.exe'
$ffmpegDir = Join-Path $runtime 'ffmpeg\bin'
$ffmpegDest = Join-Path $ffmpegDir 'ffmpeg.exe'
$ffmpegLockPath = Join-Path $root 'scripts\ffmpeg\source.lock.json'
$pyTag = ($PythonVersion -split '\.')[0..1] -join ''          # 3.12 -> 312
# pip download 必须按「目标解释器」挑轮子：构建机的系统 Python 可能不是 3.12，
# 直接下会拿到 cp313 的 pywin32 / charset_normalizer，装进 3.12 时报「没有匹配的版本」。
$targetArgs = @('--only-binary=:all:', '--python-version', (($PythonVersion -split '\.')[0..1] -join '.'), '--platform', 'win_amd64', '--implementation', 'cp')
# 这几个上游只发 sdist、没有 wheel：跨平台参数下 pip 会直接说「没有匹配的版本」，
# 必须用 --no-binary 抓源码包，安装时由 runtime 里的 setuptools 现场构建。
$sdistOnly = @('pyautogui', 'pyscreeze', 'pytweening', 'mouseinfo', 'pygetwindow', 'pyrect', 'pymsgbox')
function Test-SdistOnly($spec) {
  $n = (($spec -split '[=<>!~ ]')[0]).Trim().ToLower()
  return ($sdistOnly -contains $n)
}
if (-not $PythonUrl) {
  $PythonUrl = "https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-embed-amd64.zip"
}
$env:PIP_DISABLE_PIP_VERSION_CHECK = '1'
$env:PIP_CACHE_DIR = Join-Path $env:TEMP 'whale-pipcache'
$mirrorHost = ([uri]$Mirror).Host

function Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Info($msg) { Write-Host "  $msg" }
function Fail($msg) { Write-Host "  [x] $msg" -ForegroundColor Red; exit 1 }

function Get-Sha256([string]$path) {
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Fail "文件不存在：$path" }
  return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
}

function Assert-FFmpegBinary([string]$path, [string]$version) {
  if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
    Fail '构建 runtime 必须传入有效的 -FFmpegExe（Linux CI 构建的 FFmpeg 9.1 Windows x64 产物）'
  }
  if ((Get-Item -LiteralPath $path).Length -gt 20MB) { Fail 'FFmpeg 超过 20 MiB，拒绝替换运行时' }
  $versionOut = & $path -version 2>&1
  if ($LASTEXITCODE -ne 0) { Fail "FFmpeg 无法运行：$path" }
  $first = [string]($versionOut | Select-Object -First 1)
  if ($first -notmatch ("^ffmpeg version " + [regex]::Escape($version) + "(?:\s|$)")) {
    Fail "FFmpeg 版本不符，需要 $version，实际：$first"
  }
  return (Get-Sha256 $path)
}

function Get-File($url, $out) {
  if ((Test-Path $out) -and ((Get-Item $out).Length -gt 0)) { Info "已存在，跳过下载：$(Split-Path -Leaf $out)"; return }
  Info "下载 $url"
  & curl.exe -L --fail --silent --show-error --retry 3 --retry-delay 2 -o $out $url
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path $out)) { Fail "下载失败：$url" }
}

# 抓单个包的兜底（正常流程用不到，见第 4 步的「一次抓齐」）
# 构建机就是目标平台（Windows x64 + Python 3.12），所以不用 --platform 那套跨平台参数：
# 那套模式 pip 不解析传递依赖，只能缺一个补一个。
function Get-Wheel($name) {
  $how = if (Test-SdistOnly $name) { @('--no-binary', ':all:') } else { $targetArgs }
  & python -m pip download --dest $wheelhouse --no-deps --prefer-binary @how `
    -i $Mirror --trusted-host $mirrorHost $name 2>&1 | Out-Null
  if ($LASTEXITCODE -eq 0) { Info "  抓到 $name"; return }
  Fail "拿不到 $name（镜像源或网络问题）"
}

# 一次抓齐整个依赖闭包（含传递依赖）。以前是「缺一个补一个」，
# 31 个包要 31 轮 HTTP，慢得像卡死；这里一条命令下完。
function Get-Closure($packages) {
  Info '抓依赖闭包到 wheelhouse（含传递依赖，约 118MB）'
  $bin = @($packages | Where-Object { -not (Test-SdistOnly $_) })
  if ($bin.Count -gt 0) {
    & python -m pip download --dest $wheelhouse --prefer-binary @targetArgs `
      -i $Mirror --trusted-host $mirrorHost @bin 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail '依赖闭包下载失败（镜像源或网络问题）' }
  }
  # 只有 sdist 的那几个（pyautogui 及其纯 Python 依赖）：单独抓源码包，安装时现场构建
  & python -m pip download --dest $wheelhouse --no-deps --no-binary ':all:' `
    -i $Mirror --trusted-host $mirrorHost @sdistOnly 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail 'sdist 依赖下载失败（镜像源或网络问题）' }
  $n = (Get-ChildItem $wheelhouse -File | Measure-Object).Count
  Info "wheelhouse 现有 $n 个包"
}

# 旧缓存可能仍带有独立的版本化 EXE，命中缓存和新装依赖后都需要清理。
function Remove-LegacyImageio {
  if (Test-Path -LiteralPath $sitePackages) {
    Get-ChildItem -LiteralPath $sitePackages -Force -ErrorAction Stop |
      Where-Object { $_.Name -eq 'imageio_ffmpeg' -or $_.Name -like 'imageio_ffmpeg-*.dist-info' } |
      ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop }
  }
  if (Test-Path -LiteralPath $wheelhouse) {
    Get-ChildItem -LiteralPath $wheelhouse -File -Filter 'imageio_ffmpeg-*.whl' -ErrorAction Stop |
      ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop }
  }
}

# ---------------------------------------------------------------- 缓存快速通道
# CI 每轮都会跑这个脚本，但依赖没变时没理由重装 380MB 的包。
# runtime 目录整体命中缓存时，看指纹直接退出，把这一步从几十秒压到 1~2 秒。
# vendor/wechatauto 也要进指纹：换了 vendored 源码必须重新构建，不能命中旧 runtime
$vendorManifest = Join-Path $root 'vendor\MANIFEST.sha256'
if (-not (Test-Path $vendorManifest)) { Fail '缺少 vendor\MANIFEST.sha256；vendor/wechatauto 没有入库？' }
if (-not (Test-Path $ffmpegLockPath)) { Fail '缺少 scripts\ffmpeg\source.lock.json；FFmpeg 源码未锁定？' }
$ffmpegLock = Get-Content -LiteralPath $ffmpegLockPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$ffmpegLock.version -ne '9.1') {
  Fail ("FFmpeg 源码锁版本是 {0}，构建脚本按 9.1 校验" -f $ffmpegLock.version)
}
if (-not $FFmpegExe) { $FFmpegExe = Join-Path $root 'runtime\ffmpeg\bin\ffmpeg.exe' }
$ffmpegArtifact = (Resolve-Path -LiteralPath $FFmpegExe -ErrorAction SilentlyContinue).Path
if (-not $ffmpegArtifact) { Fail "-FFmpegExe 指向的文件不存在：$FFmpegExe" }
$ffmpegArtifactHash = Assert-FFmpegBinary $ffmpegArtifact ([string]$ffmpegLock.version)
# 在复制或命中缓存之前校验真实转码，避免坏产物覆盖可用的运行环境。
& python -B (Join-Path $root 'scripts\ffmpeg\verify_runtime.py') --exe $ffmpegArtifact
if ($LASTEXITCODE -ne 0) { Fail 'FFmpeg 组件、依赖或 wxgf 转码验证未通过（构建机需要 Pillow）' }
$vendorHash = (Get-FileHash $vendorManifest -Algorithm SHA256).Hash.ToLower()
$nodeVersion = 'v24.24.0'
$cv2Compat = Join-Path $root 'bridge\compat\cv2'
if (-not (Test-Path (Join-Path $cv2Compat '__init__.py'))) { Fail '缺少 bridge\compat\cv2\__init__.py' }
$cv2Entries = @(Get-ChildItem -LiteralPath $cv2Compat -Recurse -File |
  Where-Object { $_.FullName -notmatch '[\\/]__pycache__[\\/]' -and $_.Extension -ne '.pyc' } |
  Sort-Object FullName | ForEach-Object {
    $_.FullName.Substring($cv2Compat.Length + 1).Replace('\', '/') + ':' +
      (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
  })
$cv2Sha = [Security.Cryptography.SHA256]::Create()
$cv2Hash = [BitConverter]::ToString($cv2Sha.ComputeHash(
  [Text.Encoding]::UTF8.GetBytes(($cv2Entries -join "`n"))
)).Replace('-', '').ToLowerInvariant()
$cv2Sha.Dispose()
$pruneHash = Get-Sha256 (Join-Path $root 'scripts\prune-runtime.js')
$stamp = (@($Packages) -join '|') + "|python=$PythonVersion|vendor=$vendorHash|cv2=$cv2Hash|node=$nodeVersion|ffmpeg=$($ffmpegLock.version):$ffmpegArtifactHash|prune=$pruneHash|schema=7"
$checkCode = "import cv2, numpy as np, wechatauto, psutil, win32com, comtypes, uiautomation, pysilk; import winrt.windows.media.ocr, winrt.windows.graphics.imaging, winrt.windows.storage.streams, winrt.windows.devices.enumeration, winrt.windows.media.devices, winrt.windows.foundation, winrt.windows.foundation.collections, winrt.windows.media.playback; gray = cv2.cvtColor(np.zeros((12, 12, 3), np.uint8), cv2.COLOR_RGB2GRAY); assert cv2.matchTemplate(gray, cv2.resize(gray, (5, 5)), cv2.TM_CCOEFF_NORMED).shape == (8, 8); print('imports ok, wechatauto ' + str(getattr(wechatauto, '__version__', '')))"
$marker = Join-Path $runtime '.built'
$cachedFfmpegOk = (Test-Path -LiteralPath $ffmpegDest -PathType Leaf) -and
  ((Get-FileHash -LiteralPath $ffmpegDest -Algorithm SHA256).Hash.ToLower() -eq $ffmpegArtifactHash)
if (-not $Force -and (Test-Path (Join-Path $runtime 'runtime-id.txt')) -and
    (Test-Path $marker) -and (Test-Path $pythonExe) -and (Test-Path (Join-Path $runtime 'node.exe')) -and
    $cachedFfmpegOk -and
    ((& (Join-Path $runtime 'node.exe') -v) -eq $nodeVersion) -and
    ((Get-Content $marker -Raw -ErrorAction SilentlyContinue).Trim() -eq $stamp)) {
  Remove-LegacyImageio
  Info '运行环境已就绪（命中缓存），跳过构建'
  & $pythonExe -c $checkCode 2>&1 | Select-Object -Last 2
  if ($LASTEXITCODE -eq 0) { exit 0 }
  Info '缓存里的依赖不完整，回退到完整构建'
}

# ---------------------------------------------------------------- 0. 目录
Step '0/6 准备目录'
New-Item -ItemType Directory -Force -Path $runtime, $wheelhouse, $ffmpegDir | Out-Null
foreach ($junk in @('.temp', '.uv-cache')) {
  $p = Join-Path $runtime $junk
  if (Test-Path $p) { try { Remove-Item $p -Recurse -Force -ErrorAction Stop; Info "清掉遗留 $junk" } catch { Info "清不掉 $junk（被占用，忽略）" } }
}

# ---------------------------------------------------------------- 0.5 ffmpeg
Step '0.5/6 FFmpeg 9.1'
if (-not (Test-Path -LiteralPath $ffmpegDest -PathType Leaf) -or
    ((Get-Sha256 $ffmpegDest) -ne $ffmpegArtifactHash)) {
  Copy-Item -LiteralPath $ffmpegArtifact -Destination $ffmpegDest -Force
}
$installedFfmpegHash = Assert-FFmpegBinary $ffmpegDest ([string]$ffmpegLock.version)
if ($installedFfmpegHash -ne $ffmpegArtifactHash) { Fail '复制后的 FFmpeg 哈希与输入产物不一致' }
Info "runtime\ffmpeg\bin\ffmpeg.exe 9.1 sha256=$installedFfmpegHash"

# ---------------------------------------------------------------- 1. node
Step '1/6 node.exe'
$nodeExe = Join-Path $runtime 'node.exe'
if ($SkipNode) {
  Info '按参数跳过（复用已有 node.exe）'
} elseif ((Test-Path $nodeExe) -and -not $Force -and ((& $nodeExe -v) -eq $nodeVersion)) {
  Info "已有 node.exe $(& $nodeExe -v)"
} else {
  $sysNode = (Get-Command node -ErrorAction SilentlyContinue).Source
  if (-not $sysNode -or ((& $sysNode -v) -ne $nodeVersion)) { Fail "构建需要 Node $nodeVersion" }
  Copy-Item $sysNode $nodeExe -Force
  Info "从 $sysNode 复制，$(& $nodeExe -v)"
}

if ((& $nodeExe -v) -ne $nodeVersion) { Fail "内置 Node 版本必须为 $nodeVersion" }

# ---------------------------------------------------------------- 2. python
Step '2/6 CPython embeddable'
if ((Test-Path $pythonExe) -and -not $Force) {
  Info "已有 python：$(& $pythonExe -c 'import sys;print(sys.version.split()[0])')"
} else {
  $zip = Join-Path $env:TEMP "python-$PythonVersion-embed-amd64.zip"
  Get-File $PythonUrl $zip
  if (Test-Path $pythonDir) { Remove-Item $pythonDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $pythonDir | Out-Null
  & tar -xf $zip -C $pythonDir
  if ($LASTEXITCODE -ne 0) { Fail '解压 embeddable 失败' }
  Info "解压到 runtime\python（$(& $pythonExe -c 'import sys;print(sys.version.split()[0])')）"
}

# ._pth：不加这两行，site-packages 里的包 import 不到
$pth = Join-Path $pythonDir "python$pyTag._pth"
$wantPth = "python$pyTag.zip`r`n.`r`nLib\site-packages`r`nimport site`r`n"
if (-not (Test-Path $pth) -or ((Get-Content $pth -Raw) -ne $wantPth)) {
  [IO.File]::WriteAllText($pth, $wantPth, (New-Object Text.UTF8Encoding $false))
  Info "已修正 $(Split-Path -Leaf $pth)：加 Lib\site-packages + import site"
}

# ---------------------------------------------------------------- 3. pip 自举
Step '3/6 给 runtime 装 pip'
if (Test-Path (Join-Path $sitePackages 'pip')) {
  Info "pip 已在：$(& $pythonExe -m pip --version)"
} else {
  $sysPython = (Get-Command python -ErrorAction SilentlyContinue).Source
  if (-not $sysPython) { Fail '本机没有系统 python，无法取 pip wheel（构建机需要一份带 pip 的 Python）' }
  New-Item -ItemType Directory -Force -Path $sitePackages | Out-Null
  & $sysPython -m pip download --no-deps --only-binary=:all: --dest $wheelhouse pip setuptools wheel
  if ($LASTEXITCODE -ne 0) { Fail '下载 pip wheel 失败' }
  Get-ChildItem $wheelhouse -Filter *.whl | Where-Object { $_.Name -match '^(pip|setuptools|wheel)-' } | ForEach-Object {
    & tar -xf $_.FullName -C $sitePackages
    Info "解包 $($_.Name)"
  }
  & $pythonExe -m pip --version
  if ($LASTEXITCODE -ne 0) { Fail 'runtime python 里的 pip 不可用' }
}

# ---------------------------------------------------------------- 4. 桥接依赖（离线装，缺什么补什么）
Step '4/6 安装桥接依赖'
# 一次把整个依赖闭包抓下来（含 numpy / pyautogui 那一串传递依赖）。
# 老写法是「pip install --no-index 报第一个缺的 → 下载一个 → 再试」，
# 31 个包要 31 轮 HTTP；现在一条 pip download 下完，下面的循环只当兜底。
if (-not (Test-Path (Join-Path $wheelhouse 'wheelhouse.ok'))) {
  Get-Closure $Packages
}

$commonArgs = @('-m', 'pip', 'install', '--no-index', '--find-links', $wheelhouse,
  '--no-build-isolation', '--no-cache-dir', '--no-warn-script-location') + $Packages
# 兜底循环：万一闭包漏了某个包（或 wheelhouse 是旧缓存），还是一次补一个。
for ($round = 1; $round -le 20; $round++) {
  $out = & $pythonExe @commonArgs 2>&1
  if ($LASTEXITCODE -eq 0) { Info "依赖安装完成（第 $round 轮）"; break }
  $missing = ([regex]::Match(($out -join "`n"), 'No matching distribution found for ([A-Za-z0-9][A-Za-z0-9_.\-]*)')).Groups[1].Value
  if (-not $missing) { $out | Select-Object -Last 12; Fail '依赖安装失败（不是缺包的问题）' }
  # 补抓必须带上 $Packages 里的版本钉：只抓包名会拿到最新版，安装要求的是钉住的版本，
  # 于是每一轮都「下载成功但装不上」。4.0 的 CI 第一次跑就是这么空转 12 轮的。
  $spec = $Packages | Where-Object { (($_ -split '[=<>!~ ]')[0]) -eq $missing } | Select-Object -First 1
  if ($spec) { $missing = $spec }
  Info "缺 $missing，补抓进 wheelhouse（第 $round 轮）"
  Get-Wheel $missing
}
if ($LASTEXITCODE -ne 0) { $out | Select-Object -Last 20; Fail '依赖安装没在 20 轮内收敛' }
# 装成功才留标记：下次命中缓存时就能跳过整段下载
if ($LASTEXITCODE -eq 0) { New-Item -ItemType File -Force -Path (Join-Path $wheelhouse 'wheelhouse.ok') | Out-Null }
& $pythonExe -m pip uninstall -y winsdk opencv-python *> $null
Info '已清理旧的 winsdk / opencv-python'

Remove-LegacyImageio

# ---------------------------------------------------------------- 4.5 vendored wechatauto
# wechatauto-replica 不从 PyPI 装：仓库里 vendor/wechatauto 是固定版本的原样源码
# （见 vendor/README.md）。装之前先按 MANIFEST.sha256 逐文件核对，防止有人顺手改一行，
# 导致“仓库里的源码”和“真正装进 runtime 的代码”不是同一份。
Step '4.5/6 安装 vendored wechatauto'
$vendorPkg = Join-Path $root 'vendor\wechatauto'
$vendorDistInfo = Join-Path $vendorPkg 'dist-info'
if (-not (Test-Path (Join-Path $vendorPkg '__init__.py'))) { Fail 'vendor\wechatauto\__init__.py 不存在' }
if (-not (Test-Path (Join-Path $vendorDistInfo 'METADATA'))) { Fail 'vendor\wechatauto\dist-info\METADATA 不存在' }

$expected = @{}
foreach ($line in (Get-Content $vendorManifest -Encoding UTF8)) {
  if (-not $line -or -not $line.Trim()) { continue }
  $m = [regex]::Match($line, '^([0-9a-f]{64})  (.+)$')
  if (-not $m.Success) { Fail "MANIFEST 行格式不对：$line" }
  $expected[$m.Groups[2].Value] = $m.Groups[1].Value
}
$vendorRoot = [IO.Path]::GetFullPath((Join-Path $root 'vendor'))
$actual = @(Get-ChildItem $vendorPkg -Recurse -File)
if ($actual.Count -ne $expected.Count) {
  Fail ("vendor/wechatauto 文件数 {0} 与 MANIFEST 的 {1} 不一致：vendor/wechatauto 被手改过，请还原" -f $actual.Count, $expected.Count)
}
foreach ($f in $actual) {
  $rel = $f.FullName.Substring($vendorRoot.Length + 1).Replace('\', '/')
  if (-not $expected.ContainsKey($rel)) { Fail "$rel：vendor/wechatauto 被手改过，请还原（MANIFEST 里没有这个文件）" }
  $h = (Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower()
  if ($h -ne $expected[$rel]) { Fail "$rel：vendor/wechatauto 被手改过，请还原（哈希对不上）" }
}
Info "MANIFEST 校验通过（$($actual.Count) 个文件）"

$destPkg = Join-Path $sitePackages 'wechatauto'
$destDistInfo = Join-Path $sitePackages 'wechatauto_replica-1.3.0.13.dist-info'
# 旧元数据会让 importlib.metadata 仍读出旧版；移出运行环境并留可恢复备份。
$oldDistInfos = @(Get-ChildItem -LiteralPath $sitePackages -Directory -Filter 'wechatauto_replica-*.dist-info')
if ($oldDistInfos.Count -gt 0) {
  $distInfoBackup = Join-Path ([IO.Path]::GetTempPath()) ('whale-wechatauto-dist-info-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $distInfoBackup | Out-Null
  foreach ($oldDistInfo in $oldDistInfos) {
    $oldDistInfoPath = (Resolve-Path -LiteralPath $oldDistInfo.FullName).Path
    if ((Split-Path -Parent $oldDistInfoPath) -ne [IO.Path]::GetFullPath($sitePackages)) { Fail '旧版 wechatauto 元数据不在 site-packages 内，拒绝移动' }
    Info "备份旧版元数据：$oldDistInfoPath -> $distInfoBackup"
    Move-Item -LiteralPath $oldDistInfoPath -Destination (Join-Path $distInfoBackup $oldDistInfo.Name)
  }
}
if (Test-Path $destPkg) { Remove-Item $destPkg -Recurse -Force }
if (Test-Path $destDistInfo) { Remove-Item $destDistInfo -Recurse -Force }
Copy-Item $vendorPkg $destPkg -Recurse -Force
# dist-info 只放 site-packages 顶层（和 pip 装出来的布局一致），包目录里那份副本删掉
$nestedDistInfo = Join-Path $destPkg 'dist-info'
if (Test-Path $nestedDistInfo) { Remove-Item $nestedDistInfo -Recurse -Force }
Copy-Item $vendorDistInfo $destDistInfo -Recurse -Force
Info "已复制 vendor\wechatauto → site-packages\wechatauto"

# 版本断言：优先读包自己的 __version__，没有就退回 dist-info/METADATA
$vendorVer = ''
$verOut = & $pythonExe -c "import wechatauto; print(getattr(wechatauto,'__version__',''))" 2>&1
if ($LASTEXITCODE -eq 0 -and $verOut) { $vendorVer = ([string]($verOut | Select-Object -Last 1)).Trim() }
if (-not $vendorVer) {
  $metaLine = Select-String -Path (Join-Path $destDistInfo 'METADATA') -Pattern '^Version:\s*(.+)$' -Encoding UTF8 | Select-Object -First 1
  if ($metaLine) { $vendorVer = $metaLine.Matches[0].Groups[1].Value.Trim() }
}
if (-not $vendorVer) { Fail '拿不到 vendored wechatauto 的版本（__version__ 与 METADATA 都没有），拒绝继续构建' }
if ($vendorVer -ne '1.3.0.13') { Fail ("vendored wechatauto 版本是 {0}，脚本按 1.3.0.13 校验；升级时请同步改这里与版本测试" -f $vendorVer) }
Info "wechatauto $vendorVer（来自 vendor/，未走 PyPI）"

# ---------------------------------------------------------------- 5. pywin32 postinstall
Step '5/6 pywin32 postinstall'
$post = Get-ChildItem $sitePackages -Recurse -Filter 'pywin32_postinstall.py' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $post) {
  Info '没找到 pywin32_postinstall.py，跳过'
} else {
  & $pythonExe $post.FullName -install *> $null
  if ($LASTEXITCODE -eq 0) { Info 'COM 注册完成' }
  else { Info '注册表写入被拒（非管理员）：不影响 import 与 UIA；安装器拿到管理员权限后可再补一次' }
}

# ---------------------------------------------------------------- 5.5 本地 cv2 兼容层
Step '5.5/6 安装本地 cv2 兼容层'
$destCv2 = Join-Path $sitePackages 'cv2'
if (Test-Path $destCv2) { Remove-Item $destCv2 -Recurse -Force }
Copy-Item -LiteralPath $cv2Compat -Destination $destCv2 -Recurse -Force
Info "已复制 bridge\compat\cv2 → site-packages\cv2（sha256 $cv2Hash）"

# ---------------------------------------------------------------- 6. 自检 + manifest
Step '6/6 自检与 manifest'
$check = & $pythonExe -c $checkCode 2>&1
if ($LASTEXITCODE -ne 0) { $check | Select-Object -Last 6; Fail '依赖导入失败' }
Info $check

$listJson = & $pythonExe -m pip list --format=json --disable-pip-version-check
$packagesObj = [ordered]@{}
foreach ($p in ($listJson | ConvertFrom-Json | Sort-Object name)) { $packagesObj[$p.name] = $p.version }
# wechatauto 不是 pip 装的，pip list 里看不到；manifest 里补一行，方便事后核对版本
$packagesObj['wechatauto-replica'] = $vendorVer
foreach ($removed in @('opencv-python', 'winsdk')) {
  if ($packagesObj.Keys -contains $removed) { Fail "$removed 仍在运行环境里，拒绝生成 manifest" }
}

# ---------------------------------------------------------------- 6.5 瘦身
# 装进用户机器的东西越小越好。下面这些运行时一律用不到，删掉不损失任何功能：
#   pip / setuptools / wheel / pkg_resources —— 只给构建期装包用
#   __pycache__ / 各库自带的 tests —— 运行时不读
# 必须在 pip list 之后删，否则上面就拿不到包清单了。
Info '瘦身：删构建期工具 + 缓存 + 测试'
$before = (Get-ChildItem $pythonDir -Recurse -File | Measure-Object Length -Sum).Sum
foreach ($p in @('pip', 'setuptools', 'wheel', 'pkg_resources', '_distutils_hack')) {
  $full = Join-Path $sitePackages $p
  if (Test-Path $full) { Remove-Item $full -Recurse -Force -ErrorAction SilentlyContinue }
}
# setuptools 的 .pth 会指向已删的 _distutils_hack：留着它 Python 每次启动都打一段 traceback
Get-ChildItem $sitePackages -Filter 'distutils-precedence.pth' -ErrorAction SilentlyContinue |
  Remove-Item -Force -ErrorAction SilentlyContinue
Get-ChildItem $pythonDir -Recurse -Directory -Filter '__pycache__' -ErrorAction SilentlyContinue |
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
# 只删健康的 tests 目录（numpy\testing 这种给业务代码用的名字不在此列）
Get-ChildItem $sitePackages -Recurse -Directory -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -in @('tests', 'test') } |
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
& $nodeExe (Join-Path $root 'scripts\prune-runtime.js') $runtime
if ($LASTEXITCODE -ne 0) { Fail '运行库保守裁剪失败' }
foreach ($tool in @('pip', 'setuptools', 'wheel')) { $packagesObj.Remove($tool) }
$after = (Get-ChildItem $pythonDir -Recurse -File | Measure-Object Length -Sum).Sum
Info ("  省了 {0:N1} MB（{1:N1} → {2:N1} MB）" -f (($before - $after) / 1MB), ($before / 1MB), ($after / 1MB))

$hash = { param($p) if (Test-Path $p) { (Get-FileHash $p -Algorithm SHA256).Hash.ToLower() } else { '' } }
$pyFiles = (Get-ChildItem $pythonDir -Recurse -File | Measure-Object Length -Sum)
$manifest = [ordered]@{
  schema   = 1
  builtAt  = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
  node     = [ordered]@{ version = (& $nodeExe -v).Trim(); sha256 = (& $hash $nodeExe) }
  python   = [ordered]@{ version = $PythonVersion; tag = $pyTag; url = $PythonUrl; sha256 = (& $hash $pythonExe) }
  ffmpeg   = [ordered]@{
    version      = [string]$ffmpegLock.version
    sourceSha256 = [string]$ffmpegLock.sha256
    sha256       = $installedFfmpegHash
    path         = 'runtime/ffmpeg/bin/ffmpeg.exe'
  }
  packages = $packagesObj
  compat   = [ordered]@{ cv2 = $cv2Hash }
  pruning  = [ordered]@{ profile = 1; scriptSha256 = $pruneHash }
  sizes    = [ordered]@{
    pythonMB     = [math]::Round($pyFiles.Sum / 1MB, 1)
    wheelhouseMB = [math]::Round(((Get-ChildItem $wheelhouse -File | Measure-Object Length -Sum).Sum / 1MB), 1)
  }
}
$manifestPath = Join-Path $runtime 'manifest.json'
[IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))

# 排除构建时间，只有依赖、供应商源码或运行时二进制变化才需要重新下载完整包。
$identity = "$stamp|$($manifest.node.sha256)|$($manifest.python.sha256)|$($manifest.ffmpeg.sha256)|$($manifest.packages | ConvertTo-Json -Compress -Depth 5)"
$sha = [Security.Cryptography.SHA256]::Create()
$id = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))).Replace('-', '').ToLowerInvariant()
[IO.File]::WriteAllText((Join-Path $runtime 'runtime-id.txt'), $id, [Text.Encoding]::ASCII)
[IO.File]::WriteAllText((Join-Path $runtime '.built'), $stamp)  # 下次命中缓存时据此跳过

Write-Host "`n✓ runtime 就绪" -ForegroundColor Green
Info "python : $(& $pythonExe -c 'import sys;print(sys.version.split()[0])')（$($manifest.sizes.pythonMB) MB）"
Info "node   : $(& $nodeExe -v)"
Info "ffmpeg : $($manifest.ffmpeg.version)（$installedFfmpegHash）"
Info "包数量 : $($packagesObj.Count)"
Info "manifest: runtime\manifest.json"
& $nodeExe (Join-Path $root 'scripts\runtime-integrity.js') --write
if ($LASTEXITCODE -ne 0) { Fail '运行库逐文件清单生成失败' }
Info "提醒：wheelhouse（$($manifest.sizes.wheelhouseMB) MB）只是构建缓存，打安装包时要排除。"
