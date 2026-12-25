# 兼容旧入口：运行库已经随仓库提交，直接核对并使用，避免覆盖仓库版本。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$node = Join-Path $root 'runtime\node.exe'
$python = Join-Path $root 'runtime\python\python.exe'
if (-not (Test-Path -LiteralPath $node) -or -not (Test-Path -LiteralPath $python)) {
  throw '仓库运行库不完整，请重新获取当前仓库的 runtime 目录。'
}
& $node (Join-Path $PSScriptRoot 'runtime-integrity.js')
if ($LASTEXITCODE -ne 0) { throw '仓库运行库校验失败，请恢复 runtime 目录。' }
& $node -v
& $python -B -c "import wechatauto, psutil, win32com; print('Python bridge imports ok')"
if ($LASTEXITCODE -ne 0) { throw '仓库 Python 桥接依赖加载失败。' }
Write-Host '仓库运行库已就绪，可直接启动 WhaleLauncher.exe。' -ForegroundColor Green
