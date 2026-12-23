# 鲸鲸 · 一键终止所有
# 停掉：本目录的鲸鲸服务与微信桥接，并写 data\PAUSED 防止被启动器自动拉起
# 桌面内核通过原启动器保存并停止，不关闭启动器窗口。
param(
  [switch]$Quiet,
  [string]$AppRoot = ''
)

$utf8 = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = $utf8 } catch { }
$OutputEncoding = $utf8

$ErrorActionPreference = 'Continue'

$root = if ($AppRoot) { [IO.Path]::GetFullPath($AppRoot) } else { Split-Path -Parent $PSScriptRoot }
if (-not $root) { $root = (Get-Location).Path }
Set-Location $root
$dataDir = Join-Path $root 'data'

# GetFullPath 会把 RUNNER~1 这类 8.3 短路径展开成长路径，而进程命令行可能仍保留
# 启动时的短路径。两种写法都按同一个安装目录处理，避免把本目录服务误判为未运行。
$rootMatches = @()
if ($AppRoot -and [IO.Path]::IsPathRooted($AppRoot)) {
  $rootMatches += $AppRoot.Trim().TrimEnd('\')
}
$rootFull = $root.Trim().TrimEnd('\')
if ($rootFull -and ($rootMatches -notcontains $rootFull)) { $rootMatches += $rootFull }
try {
  $shortRoot = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($root).ShortPath
  if ($shortRoot -and ($rootMatches -notcontains $shortRoot)) { $rootMatches += $shortRoot }
} catch { }

function Say($msg, $color = 'Gray') {
  if (-not $Quiet) { Write-Host $msg -ForegroundColor $color }
}

Say ''
Say '  ==========================================' 'Cyan'
Say '    正在终止鲸鲸的所有进程' 'Cyan'
Say '  ==========================================' 'Cyan'
Say ''

$patterns = @(
  @{ Match = 'bridge\__main__.py'; Label = '微信桥接' },
  @{ Match = 'server.js';            Label = '鲸鲸服务' }
)

function Find-Targets {
  $found = @()
  $procs = Get-CimInstance Win32_Process -ErrorAction Stop
  foreach ($p in $patterns) {
    foreach ($proc in $procs) {
      if (-not $proc.CommandLine) { continue }
      if ($proc.ProcessId -eq $PID) { continue }
      if ($proc.CommandLine -notlike ('*' + $p.Match + '*')) { continue }
      # 必须属于本项目，避免误伤同名的别的 node / python
      $underRoot = $proc.CommandLine.IndexOf($root, [StringComparison]::OrdinalIgnoreCase) -ge 0
      if (-not $underRoot) {
        foreach ($rootMatch in $rootMatches) {
          if ($proc.CommandLine.IndexOf([string]$rootMatch, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $underRoot = $true
            break
          }
        }
      }
      if (-not $underRoot) { continue }
      # 别碰 DeepSeek Harness 自己的子进程，只杀真正跑 server.js 的那个
      if ($proc.Name -eq 'DSH Desktop.exe' -and $p.Match -ne 'server.js') { continue }
      $found += [pscustomobject]@{
        Pid = $proc.ProcessId
        Label = $p.Label
        Desktop = $proc.CommandLine -match '(?:^|\s)"?--desktop-pipe"?(?:\s|$)'
      }
    }
  }
  return $found
}

# 复用 PhoneControl 的本机鉴权和安装目录标识，不将凭据传给子进程或写进日志。
function Request-DesktopStop([int]$KernelPid) {
  # 启动器按实际启动目录注册；长路径与 8.3 路径可能指向同一目录，但标识不同。
  $files = @()
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    foreach ($candidate in $rootMatches) {
      $bytes = [Text.Encoding]::UTF8.GetBytes($candidate.ToUpperInvariant())
      $id = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
      $path = Join-Path $env:LOCALAPPDATA "WhaleGirlRemoteConsole\launcher-$id.json"
      if (Test-Path -LiteralPath $path -PathType Leaf) { $files += $path }
    }
  } finally { $sha.Dispose() }
  if ($files.Count -ne 1) { return $false }
  $target = Get-Content -LiteralPath $files[0] -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
  if ($target.key -isnot [string] -or $target.key -cnotmatch '^[A-F0-9]{64}$' -or $target.port -lt 1 -or $target.port -gt 65535) { return $false }
  $client = New-Object Net.Sockets.TcpClient
  try {
    $connection = $client.ConnectAsync('127.0.0.1', [int]$target.port)
    if (-not $connection.Wait(2500)) { return $false }
    $stream = $client.GetStream()
    $stream.WriteTimeout = 2500
    $request = @{ action = 'stop-owned-kernel'; payload = @{ pid = $KernelPid } } | ConvertTo-Json -Compress
    $message = [Text.Encoding]::UTF8.GetBytes($target.key + ' ' + $request + [char]10)
    $stream.Write($message, 0, $message.Length)
    $buffer = New-Object byte[] 4096
    $length = 0
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
      if ($length -eq $buffer.Length -or $watch.ElapsedMilliseconds -ge 25000) { return $false }
      $stream.ReadTimeout = [Math]::Max(1, [int](25000 - $watch.ElapsedMilliseconds))
      $read = $stream.Read($buffer, $length, $buffer.Length - $length)
      $length += $read
    } while ($read -gt 0)
    $result = [Text.Encoding]::UTF8.GetString($buffer, 0, $length) | ConvertFrom-Json -ErrorAction Stop
    return ($result.ok -is [bool] -and $result.ok -and $result.pid -eq $KernelPid)
  } finally { $client.Dispose() }
}

# 停止前先保存当前记忆；失败时保留服务，避免强杀丢掉尚未写盘的数据。
$port = 0
try {
  $value = [int](Get-Content -LiteralPath (Join-Path $dataDir 'server-port.txt') -Raw -ErrorAction Stop)
  if ($value -gt 0 -and $value -lt 65536) { $port = $value }
} catch { }
$services = @(Find-Targets | Where-Object { $_.Label -eq '鲸鲸服务' })
$serviceIds = @($services | ForEach-Object { [int]$_.Pid })
$desktopStopped = $false
if ($services.Count -gt 1) {
  Say '  发现多个内核，无法确认归属，请从启动器停止内核。' 'Yellow'
  exit 1
} elseif ($services.Count -eq 1 -and $services[0].Desktop) {
  try {
    $owner = Get-Content -LiteralPath (Join-Path $dataDir '.data.lock') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($owner.version -ne 1 -or $owner.host -ine [Environment]::MachineName -or [int]$owner.pid -ne $serviceIds[0]) {
      throw 'lock'
    }
    if (-not (Request-DesktopStop $serviceIds[0])) { throw 'stop' }
    if (@(Find-Targets).Count -ne 0) { throw 'running' }
    $desktopStopped = $true
  } catch {
    Say '  未确认桌面内核已安全停止，请从启动器停止内核。没有执行强制终止。' 'Yellow'
    exit 1
  }
} elseif ($serviceIds.Count -gt 0) {
  try {
    if (-not $port) { throw '未发现 HTTP 监听记录。若使用桌面本地连接，请从启动器停止内核后再运行此脚本。' }
    $health = Invoke-RestMethod -Uri "http://127.0.0.1:$port/healthz" -TimeoutSec 3 -ErrorAction Stop
    if ($health.ok -ne $true -or $health.up -ne $true -or $health.service -ne 'whale-girl' -or -not $health.pid -or $serviceIds -notcontains [int]$health.pid) {
      throw '无法确认本目录的内核身份'
    }
    $lockFile = Join-Path $dataDir '.data.lock'
    $owner = Get-Content -LiteralPath $lockFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    if ($owner.version -ne 1 -or -not $owner.pid -or -not $owner.host) { throw '无法确认本目录的数据锁身份' }
    if (([string]$owner.host) -ine ([Environment]::MachineName)) { throw '数据锁来自另一台主机' }
    if ([int]$owner.pid -ne [int]$health.pid) { throw '无法确认本目录的数据锁身份' }
    $configPath = Join-Path $root 'data\config.json'
    if (-not (Test-Path -LiteralPath $configPath)) { $configPath = Join-Path $root 'config.json' }
    $settings = Get-Content -LiteralPath $configPath -Encoding UTF8 -Raw -ErrorAction Stop | ConvertFrom-Json
    $token = if ($null -ne $settings.gateway.wechat.inboundToken) { [string]$settings.gateway.wechat.inboundToken } else { 'change-me-wechat' }
    $headers = @{}
    if ($token) { $headers['x-bot-token'] = $token }
    $saved = Invoke-RestMethod -Headers $headers -Uri "http://127.0.0.1:$port/api/runtime/prepare-stop" -Method Post -ContentType 'application/json' -Body '{}' -TimeoutSec 10 -ErrorAction Stop
    if (-not $saved.ok) { throw '记忆保存失败' }
    Say '  · 最新记忆已保存并备份'
  } catch {
    Say ('  保存未完成，已取消终止，服务保留运行：' + $_.Exception.Message) 'Yellow'
    exit 1
  }
}

# 1) 确认目标并完成保存后才允许暂停。失败时不遗留新标记，也不清掉原有暂停。
try {
  New-Item -ItemType Directory -Path $dataDir -Force -ErrorAction Stop | Out-Null
  Set-Content -LiteralPath (Join-Path $dataDir 'PAUSED') -Value ([string](Get-Date -Format 'o')) -Encoding UTF8 -ErrorAction Stop
  Say '  · 已写入 data\PAUSED（防止自动重启）'
} catch {
  Say ('  ! 无法写入暂停标记，不执行强制终止：' + $_.Exception.Message) 'Yellow'
  exit 1
}

if ($desktopStopped) {
  Say '  启动器已确认保存并停止，手动启动或重启桥接即可恢复。' 'Green'
  exit 0
}

# 2) 多轮清扫：杀父进程的时候可能正好有子进程在启动，多扫两遍才干净
$killed = New-Object System.Collections.ArrayList
for ($pass = 1; $pass -le 3; $pass++) {
  $targets = @(Find-Targets | Sort-Object Pid -Unique)
  if ($targets.Count -eq 0) { break }
  foreach ($t in $targets) {
    if ($t.Pid -eq $PID) { continue }
    if ($t.Desktop -or ($t.Label -eq '鲸鲸服务' -and $serviceIds -notcontains [int]$t.Pid)) { continue }
    $null = & taskkill.exe /PID $t.Pid /T /F 2>&1
    if ($LASTEXITCODE -eq 0) {
      [void]$killed.Add(('{0} pid {1}' -f $t.Label, $t.Pid))
      Say ('  · 已停止 ' + $t.Label + ' pid ' + $t.Pid)
    }
  }
  Start-Sleep -Milliseconds 700
}

# 3) 确认结果
Start-Sleep -Milliseconds 700
$left = @(Find-Targets | Sort-Object Pid -Unique)

Say ''
if ($left.Count -eq 0) {
  if ($killed.Count -eq 0) {
    Say '  没有在跑的东西，已经是停着的状态。' 'Green'
  } else {
    Say ('  已全部终止，共 ' + $killed.Count + ' 个进程。') 'Green'
  }
} else {
  Say '  还有没停干净的：' 'Yellow'
  foreach ($x in $left) { Say ('    - ' + $x.Label + ' pid ' + $x.Pid) 'Yellow' }
  Say '  再运行一次这个脚本，或者用任务管理器结束。' 'Yellow'
}
Say ''
Say '  恢复方法：在启动器点「启动」或「重启桥接」，桥接启动成功后会清掉 data\PAUSED。'
Say ''
