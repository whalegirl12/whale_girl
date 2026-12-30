# 鲸鲸托盘：常驻通知区，状态取自内核真实接口
# 图标生命周期跟随鲸鲸：鲸鲸在跑就有图标，全停了图标自动消失
# 用法：powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File whale-tray.ps1
# 自检（不占托盘、不建图标）：powershell.exe -STA -NoProfile -File whale-tray.ps1 -SelfTest [-Do status|restart-kernel|restart-bridge|open-launcher|open-wechat]
param([switch]$SelfTest, [string]$Do = 'status')

$ErrorActionPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$Root    = Split-Path -Parent $PSScriptRoot
$Exe     = Join-Path $Root 'WhaleLauncher.exe'
$Node    = Join-Path $Root 'runtime\node.exe'
$Python  = Join-Path $Root 'runtime\python\python.exe'
$DataDir = Join-Path $Root 'data'
$LogFile = Join-Path $DataDir 'tray.log'

# 微信路径：优先问正在跑的微信要 exe 路径，没在跑就按常见安装位置找（不再写死某台机器的路径）
function Find-WeChatExe {
  try {
    $wx = @(Get-Process -Name Weixin -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($wx -and $wx.Path) { return $wx.Path }
  } catch { }
  foreach ($p in @(
      (Join-Path $env:ProgramFiles 'Tencent\Weixin\Weixin.exe'),
      (Join-Path ${env:ProgramFiles(x86)} 'Tencent\Weixin\Weixin.exe'),
      (Join-Path $env:ProgramFiles 'Tencent\WeChat\WeChat.exe'),
      (Join-Path ${env:ProgramFiles(x86)} 'Tencent\WeChat\WeChat.exe'))) {
    if ($p -and (Test-Path -LiteralPath $p)) { return $p }
  }
  return ''
}
$WeChat  = Find-WeChatExe

# 单实例：已经在托盘里就不再开第二个（自检模式只是跑函数，不抢托盘）
$mutex = $null
if (-not $SelfTest) {
  $mutex = New-Object System.Threading.Mutex($false, 'Local\WhaleTrayIcon')
  if (-not $mutex.WaitOne(0)) { exit }
}

function Write-Log([string]$m) {
  try {
    ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) | Add-Content -LiteralPath $LogFile -Encoding UTF8
  } catch { }
}

Add-Type -Namespace Wing -Name Api -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
'@

# 管道模式重启用：给进程指定退出码（启动器看到桥接 exit code !=0/1/2 会自己 3 秒后重连）、
# 模拟鼠标点启动器顶栏的「启动」按钮
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WhaleNative {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr h, uint code);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static bool Terminate(int pid, uint code) {
    IntPtr h = OpenProcess(0x0001, false, pid);
    if (h == IntPtr.Zero) return false;
    bool ok = TerminateProcess(h, code);
    CloseHandle(h);
    return ok;
  }
  public static void ClickAt(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(120);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);   // LEFTDOWN
    System.Threading.Thread.Sleep(40);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);   // LEFTUP
  }
}
'@

# 启动器「最小化到后台」是把窗口 SW_HIDE 收进托盘，这时 Process.MainWindowHandle 会变成 0：
# 托盘/桌面快捷方式要按进程枚举顶层窗口（类名 FLUTTER_RUNNER_WIN32_WINDOW）才找得到它。
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class WhaleWin {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hWnd, StringBuilder sb, int max);
  [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
  public static IntPtr FindLauncherWindow(int pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      uint p;
      GetWindowThreadProcessId(h, out p);
      if ((int)p != pid) return true;
      StringBuilder sb = new StringBuilder(64);
      GetClassName(h, sb, 64);
      if (sb.ToString() == "FLUTTER_RUNNER_WIN32_WINDOW") { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
'@

function Get-KernelProcs {
  @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -like '*server.js*' })
}
function Get-BridgeProcs {
  @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -like '*bridge\__main__.py*' -or $_.CommandLine -like '*bridge/__main__.py*' -or $_.CommandLine -like '*wechatauto_bridge*' })
}
function Get-LauncherWin {
  Get-Process -Name WhaleLauncher | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
}

# 找启动器窗口句柄：先用 MainWindowHandle（最小化到任务栏时还在）；「最小化到后台」隐藏进托盘后
# 它是 0，要按进程枚举顶层窗口才找得到。找不到返回 [IntPtr]::Zero。
function Get-LauncherHwnd {
  $procs = @(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue)
  foreach ($p in $procs) {
    if ($p.MainWindowHandle -ne 0) { return $p.MainWindowHandle }
  }
  foreach ($p in $procs) {
    $h = [WhaleWin]::FindLauncherWindow($p.Id)
    if ($h -ne [IntPtr]::Zero) { return $h }
  }
  return [IntPtr]::Zero
}
function Test-LauncherRunning {
  @(Get-Process -Name WhaleLauncher).Count -gt 0
}

# 快速端口探测：以前用 Invoke-RestMethod 打不开的 127.0.0.1:8787 要干等满 TimeoutSec 2 秒
# （PS 5.1 对 localhost 拒绝连接不会立刻失败），5 秒一次的定时器 + 右键菜单 Opening 都在
# UI 线程上跑它 → 右键要卡 2 秒多才弹菜单。TcpClient 连接失败/超时 60ms 就返回。
function Test-PortOpen([int]$port, [int]$timeoutMs = 60) {
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $ar = $client.BeginConnect('127.0.0.1', $port, $null, $null)
    if ($ar.AsyncWaitHandle.WaitOne($timeoutMs)) {
      try { $client.EndConnect($ar); return $true } catch { return $false }
    }
    return $false
  } catch { return $false } finally {
    try { $client.Close() } catch { }
  }
}

# 状态用的快速进程识别：按可执行文件路径（都在 E:\AI\WhaleGirl 下）认自家人，
# 不走 WMI/CIM（PS5.1 里 Get-CimInstance Win32_Process 要 200ms 上下，还每 5 秒跑两次）。
# 停止/重启这些真动进程的操作仍然用 Get-KernelProcs / Get-BridgeProcs（按命令行精确匹配）。
function Get-WhaleProcsFast {
  $out = @{ Node = @(); Python = @(); Launcher = @() }
  foreach ($p in @(Get-Process -Name node,python,WhaleLauncher -ErrorAction SilentlyContinue)) {
    $path = ''
    try { $path = [string]$p.Path } catch { $path = '' }
    if (-not $path -or -not $path.StartsWith($Root, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
    switch ($p.ProcessName) {
      'WhaleLauncher' { $out.Launcher += $p }
      'node' { $out.Node += $p }
      'python' { $out.Python += $p }
    }
  }
  return $out
}

# 状态：以内核 /api/status 为准，进程只做辅助
function Get-WhaleStatus {
  $st = [pscustomobject]@{
    Kernel = '已停止'; Bridge = '已停止'; WeChat = ''
    KernelOk = $false; BridgeOk = $false; BridgeProc = $false; Launcher = $false; Http = $false
  }
  $fast = Get-WhaleProcsFast
  $st.Launcher = $fast.Launcher.Count -gt 0

  # 4.6.4 启动器用 --desktop-pipe 启动内核时不开 8787 HTTP 端口，所以 HTTP 只当加分项，进程存在也算运行中
  $raw = $null
  if (Test-PortOpen 8787 60) {
    try { $raw = Invoke-RestMethod -Uri 'http://127.0.0.1:8787/api/status' -TimeoutSec 2 } catch { }
  }

  if ($raw) {
    $st.Http = $true
    $st.KernelOk = $true
    $st.Kernel = '运行中'
    $g = $null
    if ($raw.gateways) { $g = @($raw.gateways)[0] }
    if ($g -and $g.bridge) {
      if ($g.bridge.online -eq $true) { $st.Bridge = '在线'; $st.BridgeOk = $true }
      else { $st.Bridge = '离线' }
      if ($g.bridge.accountOk -eq $true) { $st.WeChat = '微信已登录' }
      elseif ($g.bridge.accountOk -eq $false) { $st.WeChat = '微信未登录' }
    }
  }

  if ($fast.Node.Count -gt 0) {
    $st.KernelOk = $true
    if ($st.Kernel -eq '已停止') { $st.Kernel = '运行中' }
  }

  if ($fast.Python.Count -gt 0) {
    $st.BridgeProc = $true
    if (-not $st.BridgeOk) {
      if (-not $raw) { $st.Bridge = '运行中' } elseif ($st.Bridge -eq '已停止') { $st.Bridge = '离线' }
    }
  } else {
    if (-not $st.BridgeOk) { $st.Bridge = '已停止' }
  }

  return $st
}

function Open-Launcher {
  $h = Get-LauncherHwnd
  if ($h -ne [IntPtr]::Zero) {
    # 窗口还在（可能最小化在任务栏，或「最小化到后台」隐藏进了托盘）→ 直接恢复它
    [Wing.Api]::ShowWindow($h, 9) | Out-Null
    [Wing.Api]::SetForegroundWindow($h) | Out-Null
    Write-Log '从托盘恢复启动器窗口'
    return
  }
  Start-Process -FilePath $Exe -WorkingDirectory $Root
  Write-Log '从托盘打开启动器'
  Start-Sleep -Seconds 4
  $h2 = Get-LauncherHwnd
  if ($h2 -ne [IntPtr]::Zero) {
    [Wing.Api]::ShowWindow($h2, 9) | Out-Null
    [Wing.Api]::SetForegroundWindow($h2) | Out-Null
  }
}
function Open-WeChat {
  $w = Get-Process -Name Weixin | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
  if ($w) {
    [Wing.Api]::ShowWindow($w.MainWindowHandle, 9) | Out-Null
    [Wing.Api]::SetForegroundWindow($w.MainWindowHandle) | Out-Null
  } elseif ($WeChat) {
    Start-Process -FilePath $WeChat
  } else {
    Write-Log '没找到微信安装路径，无法打开微信'
  }
}

function Start-Kernel {
  if (@(Get-KernelProcs).Count -eq 0) {
    Start-Process -FilePath $Node -ArgumentList 'server.js','--no-browser' -WorkingDirectory $Root -WindowStyle Hidden
    Write-Log '启动内核'
  }
}
function Start-Bridge {
  if (@(Get-BridgeProcs).Count -eq 0) {
    if (-not (Test-KernelHttp) -and @(Get-KernelProcs).Count -gt 0) {
      Write-Log '内核为启动器管道模式（无 8787 HTTP），托盘无法直连桥接，需在启动器「微信桥接」页重启'
      try { $tray.ShowBalloonTip(4000, '请用启动器重启桥接', '内核是启动器用管道模式启动的，托盘接不上桥接。请打开启动器 → 微信桥接 → 重启桥接。', [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
      return
    }
    # 托盘由 run-tray.vbs 拉起的是 Windows PowerShell 5.1，它的 Start-Process 没有 -Environment
    # （那是 PowerShell 7.4+ 的参数）。以前写在这上面：参数绑定失败被顶部 SilentlyContinue 吞掉，
    # 日志还写「启动微信桥接」，实际桥接根本没起来 → 右键重启桥接一直没反应。
    # 改成先设到当前进程环境（子进程继承）再启动，并保留失败日志。
    $env:PYTHONIOENCODING = 'utf-8'
    $env:PYTHONUTF8 = '1'
    try {
      Start-Process -FilePath $Python -ArgumentList '-u','bridge\__main__.py' -WorkingDirectory $Root -WindowStyle Hidden -RedirectStandardError (Join-Path $DataDir 'bridge-console.err.log') -ErrorAction Stop
      Write-Log '启动微信桥接'
    } catch {
      Write-Log ('启动微信桥接失败：' + $_.Exception.Message)
    }
  }
}
function Stop-Kernel {
  $n = 0
  Get-KernelProcs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force; $n++ }
  Write-Log ("停止内核，结束 $n 个进程")
}
function Stop-Bridge {
  $n = 0
  Get-BridgeProcs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force; $n++ }
  Write-Log ("停止微信桥接，结束 $n 个进程")
}
function Stop-Launcher {
  $n = 0
  @(Get-Process -Name WhaleLauncher) | ForEach-Object { Stop-Process -Id $_.Id -Force; $n++ }
  if ($n -gt 0) { Write-Log ("关闭启动器，结束 $n 个进程") }
}
function Restart-Kernel {
  # 4.6.4：内核改成托盘的标准方式（HTTP 8787）拉起，桥接也要一起重新接上
  Stop-Bridge
  Stop-Kernel
  Start-Sleep -Seconds 2
  Start-Kernel
  Start-Sleep -Seconds 2
  Start-Bridge
}
function Restart-Bridge {
  Stop-Bridge
  Start-Sleep -Seconds 2
  Start-Bridge
}
function Test-KernelHttp {
  if (-not (Test-PortOpen 8787 60)) { return $false }
  try { $null = Invoke-RestMethod -Uri 'http://127.0.0.1:8787/api/status' -TimeoutSec 2; return $true } catch { return $false }
}

# 4.6.4 管道模式（启动器在跑，内核是 --desktop-pipe 子进程，没有 8787 HTTP）：
# 内核/桥接都是启动器的子进程，托盘不能像独立 HTTP 模式那样「杀掉再自己 Start」——
#   · 桥接：Stop-Process（退出码 1）会被启动器当成正常退出不重拉；改成用退出码 7 结束 →
#     启动器日志「桥接请求重新连接，3 秒后重试」→ 它自己重连桥接。
#   · 内核：结束内核后启动器顶栏按钮变回「启动」→ 托盘模拟点一下，
#     让启动器自己 startAll()（管道内核+桥接都由启动器托管，界面状态一致）；
#     点不到/没起来再退回老办法（HTTP 8787 独立内核 + 桥接）。
function Test-PipeMode {
  if (-not (Test-LauncherRunning)) { return $false }
  return -not (Test-KernelHttp)
}

# 模拟点启动器顶栏右上角的「启动/停止」胶囊按钮（位置 = 窗口右边缘往左 63、上边缘往下 62；1440×920 窗口实测）
function Invoke-LauncherStartClick {
  $h = Get-LauncherHwnd
  if ($h -eq [IntPtr]::Zero) { return $false }
  [Wing.Api]::ShowWindow($h, 9) | Out-Null
  [Wing.Api]::SetForegroundWindow($h) | Out-Null
  Start-Sleep -Milliseconds 500
  $r = New-Object WhaleNative+RECT
  if (-not [WhaleNative]::GetWindowRect($h, [ref]$r)) { return $false }
  $x = $r.Right - 63
  $y = $r.Top + 62
  [WhaleNative]::ClickAt($x, $y)
  Write-Log ("已点启动器顶栏按钮 ($x,$y) 窗口=$($r.Left),$($r.Top),$($r.Right),$($r.Bottom)")
  return $true
}

function Restart-KernelPipe {
  Write-Log '管道模式重启内核：结束内核/桥接 → 点启动器的「启动」按钮重新拉起'
  Stop-Bridge
  Stop-Kernel
  Start-Sleep -Seconds 3
  if (Invoke-LauncherStartClick) {
    for ($i = 0; $i -lt 40; $i++) {
      Start-Sleep -Milliseconds 500
      if ((@(Get-KernelProcs).Count -gt 0) -and (@(Get-BridgeProcs).Count -gt 0)) { break }
    }
  }
  if (@(Get-KernelProcs).Count -eq 0) {
    Write-Log '点启动按钮后内核没起来，退回 8787 独立内核 + 桥接'
    Start-Kernel
    Start-Sleep -Seconds 2
    Start-Bridge
  }
  Write-Log ('管道模式重启内核完成：内核 {0} 个 / 桥接 {1} 个' -f @(Get-KernelProcs).Count, @(Get-BridgeProcs).Count)
}

function Restart-BridgePipe {
  $old = @(Get-BridgeProcs | ForEach-Object { [int]$_.ProcessId })
  if ($old.Count -eq 0) {
    Write-Log '管道模式重启桥接：当前没有桥接进程，改走重启内核'
    Restart-KernelPipe
    return
  }
  foreach ($p in $old) { [void][WhaleNative]::Terminate($p, 7) }
  Write-Log ('管道模式重启桥接：桥接以退出码 7 结束 pid=' + ($old -join ',') + '，等启动器 3 秒后自动重连')
  for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Milliseconds 500
    $now = @(Get-BridgeProcs | ForEach-Object { [int]$_.ProcessId } | Where-Object { $old -notcontains $_ })
    if ($now.Count -gt 0) { Write-Log ('管道模式重启桥接完成：新桥接 pid=' + ($now -join ',')); return }
  }
  Write-Log '管道模式重启桥接：15 秒内没等到新桥接（可再点托盘重启，或打开启动器看微信桥接页）'
}

function Invoke-RestartKernelAction {
  if (Test-PipeMode) { Restart-KernelPipe } else { Restart-Kernel }
}
function Invoke-RestartBridgeAction {
  if (Test-PipeMode) { Restart-BridgePipe } else { Restart-Bridge }
}
function Invoke-StartWhaleAction {
  if (Test-PipeMode) {
    $st = Get-WhaleStatus
    if ($st.KernelOk) {
      Write-Log '托盘：启动器在运行，内核/桥接由启动器托管，无需单独启动'
      try { $tray.ShowBalloonTip(3000, '鲸鲸正在运行', '启动器在管着内核和桥接，不用单独启动。', [System.Windows.Forms.ToolTipIcon]::Info) } catch { }
      return
    }
    Restart-KernelPipe
    return
  }
  Start-Kernel
  Start-Sleep -Seconds 2
  Start-Bridge
}
function Stop-Whale {
  # 4.6.4：正常关窗口 = 启动器优雅停止（会做停止前记忆快照）；优先让启动器自己收尾
  $l = @(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue)
  if ($l.Count -gt 0) {
    # 告诉启动器：这次是托盘菜单的「停止 / 退出」，不用再弹「最小化到后台 / 退出鲸鲸」选择框，
    # 直接优雅退出（启动器读到会把标记删掉；超过 20 秒的旧标记启动器会忽略）。
    try { Set-Content -LiteralPath (Join-Path $DataDir 'tray-exit.request') -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Encoding UTF8 } catch { }
    foreach ($p in $l) {
      $h = $p.MainWindowHandle
      if ($h -eq [IntPtr]::Zero) { $h = [WhaleWin]::FindLauncherWindow($p.Id) }
      if ($h -ne [IntPtr]::Zero) {
        # 隐藏进托盘的窗口没有 MainWindowHandle，CloseMainWindow 是空操作 → 直接给它的顶层窗口发 WM_CLOSE
        [void][WhaleWin]::PostMessageW($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
      }
    }
    for ($i = 0; $i -lt 30; $i++) {
      Start-Sleep -Milliseconds 500
      if (@(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue).Count -eq 0) { break }
    }
    Write-Log '托盘请求关闭启动器（优雅停止）'
  }
  for ($i = 0; $i -lt 24; $i++) {
    if ((@(Get-KernelProcs).Count -eq 0) -and (@(Get-BridgeProcs).Count -eq 0)) { break }
    Start-Sleep -Milliseconds 500
  }
  if (@(Get-KernelProcs).Count -gt 0) { Stop-Kernel }
  if (@(Get-BridgeProcs).Count -gt 0) { Stop-Bridge }
  if (@(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue).Count -gt 0) { Stop-Launcher }
  Remove-Item -LiteralPath (Join-Path $DataDir 'tray-exit.request') -ErrorAction SilentlyContinue
  Write-Log '停止鲸鲸（托盘）'
}
function Exit-Tray {
  Write-Log '托盘退出'
  $script:timer.Stop()
  $tray.Visible = $false
  $tray.Dispose()
  [System.Windows.Forms.Application]::Exit()
}

# 当前这套鲸鲸的运行指纹：任一组件重启，指纹就变
function Get-RunSignature {
  $parts = @()
  $l = @(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue) | Select-Object -First 1
  if ($l) { $parts += ('L' + $l.StartTime.ToString('yyyyMMddHHmmss')) }
  $k = @(Get-KernelProcs) | Select-Object -First 1
  if ($k) { $parts += ('K' + $k.CreationDate.ToString('yyyyMMddHHmmss')) }
  $b = @(Get-BridgeProcs) | Select-Object -First 1
  if ($b) { $parts += ('B' + $b.CreationDate.ToString('yyyyMMddHHmmss')) }
  return ($parts -join '_')
}

# 用户主动"只关图标"：记下这次运行的指纹，兜底脚本看到同指纹就不再补图标
function Set-Muted([string]$sig) {
  try {
    (@{ sig = $sig; at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json -Compress) |
      Set-Content -LiteralPath (Join-Path $DataDir 'tray-muted.json') -Encoding UTF8
  } catch { }
}

# ---------- 自检（-SelfTest：不建托盘图标，只跑函数） ----------
if ($SelfTest) {
  $t0 = Get-Date
  $st = Get-WhaleStatus
  $ms = [int]((Get-Date) - $t0).TotalMilliseconds
  "status ${ms}ms: kernel=$($st.Kernel) bridge=$($st.Bridge) wechat=$($st.WeChat) kernelOk=$($st.KernelOk) bridgeProc=$($st.BridgeProc) launcher=$($st.Launcher) http=$($st.Http)"
  "pipeMode=$(Test-PipeMode) portOpen8787=$(Test-PortOpen 8787 60) kernelHttp=$(Test-KernelHttp)"
  "cim: kernel=$(@(Get-KernelProcs).Count) bridge=$(@(Get-BridgeProcs).Count) launcher=$(@(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue).Count)"
  switch ($Do) {
    'restart-kernel' {
      Invoke-RestartKernelAction
      Start-Sleep -Seconds 2
      $st2 = Get-WhaleStatus
      "after: kernel=$($st2.Kernel) bridge=$($st2.Bridge) launcher=$($st2.Launcher) kernelOk=$($st2.KernelOk) bridgeProc=$($st2.BridgeProc)"
    }
    'restart-bridge' {
      Invoke-RestartBridgeAction
      Start-Sleep -Seconds 2
      $st2 = Get-WhaleStatus
      "after: kernel=$($st2.Kernel) bridge=$($st2.Bridge) launcher=$($st2.Launcher) kernelOk=$($st2.KernelOk) bridgeProc=$($st2.BridgeProc)"
    }
    'start-whale' { Invoke-StartWhaleAction }
    'open-launcher' { Open-Launcher }
    'open-wechat' { Open-WeChat }
    'stop' { Stop-Whale }
  }
  exit 0
}

# ---------- 托盘 ----------
$tray = New-Object System.Windows.Forms.NotifyIcon
try {
  $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($Exe)
  if ($ico) { $tray.Icon = $ico } else { $tray.Icon = [System.Drawing.SystemIcons]::Application }
} catch { $tray.Icon = [System.Drawing.SystemIcons]::Application }

$init = Get-WhaleStatus
$tray.Text = ('鲸鲸 · 内核{0} · 桥接{1}' -f $init.Kernel, $init.Bridge)
$tray.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.add_Opening({
  $st = Get-WhaleStatus
  $menu.Items.Clear()

  $mi = New-Object System.Windows.Forms.ToolStripMenuItem(('内核 {0} · 桥接 {1}' -f $st.Kernel, $st.Bridge))
  $mi.Enabled = $false
  $menu.Items.Add($mi) | Out-Null

  $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

  $a = New-Object System.Windows.Forms.ToolStripMenuItem('打开启动器')
  $a.add_Click({ Open-Launcher })
  $menu.Items.Add($a) | Out-Null

  $b = New-Object System.Windows.Forms.ToolStripMenuItem('打开微信')
  $b.add_Click({ Open-WeChat })
  $menu.Items.Add($b) | Out-Null

  $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

  $c = New-Object System.Windows.Forms.ToolStripMenuItem('重启内核')
  $c.add_Click({ Invoke-RestartKernelAction })
  $menu.Items.Add($c) | Out-Null

  $d = New-Object System.Windows.Forms.ToolStripMenuItem('重启微信桥接')
  $d.add_Click({ Invoke-RestartBridgeAction })
  $menu.Items.Add($d) | Out-Null

  $e = New-Object System.Windows.Forms.ToolStripMenuItem('启动鲸鲸（内核+桥接）')
  $e.add_Click({ Invoke-StartWhaleAction })
  $menu.Items.Add($e) | Out-Null

  $es = New-Object System.Windows.Forms.ToolStripMenuItem('停止鲸鲸（保留图标）')
  $es.add_Click({ Stop-Whale })
  $menu.Items.Add($es) | Out-Null

  $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

  $f = New-Object System.Windows.Forms.ToolStripMenuItem('退出鲸鲸并关闭图标')
  $f.add_Click({ Stop-Whale; Start-Sleep -Milliseconds 300; Exit-Tray })
  $menu.Items.Add($f) | Out-Null

  $g = New-Object System.Windows.Forms.ToolStripMenuItem('只关图标（鲸鲸继续运行）')
  $g.add_Click({ Set-Muted (Get-RunSignature); Write-Log '用户只关图标'; Exit-Tray })
  $menu.Items.Add($g) | Out-Null
})
$tray.ContextMenuStrip = $menu
$tray.add_DoubleClick({ Open-Launcher })

$script:seenRunning = ($init.KernelOk -or $init.BridgeProc -or $init.Launcher)
$script:hadLauncher = [bool](Get-LauncherWin)
$script:armedAt = (Get-Date).AddSeconds(60)

$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 5000
$script:timer.add_Tick({
  $st = Get-WhaleStatus
  $tray.Text = ('鲸鲸 · 内核{0} · 桥接{1}' -f $st.Kernel, $st.Bridge)

  $hasWin = [bool](Get-LauncherWin)
  if ($script:hadLauncher -and -not $hasWin) {
    if ($st.KernelOk -or $st.BridgeProc) {
      $tray.ShowBalloonTip(4000, '鲸鲸还在后台运行', '启动器窗口关了，内核和桥接还在跑。右键这个图标可以打开，也能退出鲸鲸。', [System.Windows.Forms.ToolTipIcon]::Info)
      Write-Log '启动器窗口关闭，内核仍在跑，托盘已提示'
    } else {
      Write-Log '启动器窗口关闭（鲸鲸已停止），托盘保留'
    }
  }
  $script:hadLauncher = $hasWin

  if ($st.KernelOk -or $st.BridgeProc -or $st.Launcher) { $script:seenRunning = $true }

  # 鲸鲸全停了也**不再自动撤图标**。
  #
  # 早先是"图标跟着鲸鲸消失"，于是每次鲸鲸再启动都得有人把图标补回来 —— 那个"人"
  # 就是每分钟起一个 PowerShell 的计划任务，任务栏上 PowerShell 图标一直闪。
  # 现在托盘常驻：鲸鲸停了就显示"未运行"，用户点图标/菜单就能再拉起来；
  # 只有用户自己点"退出"时图标才消失。这样整机只需要登录时起一次托盘进程。
  if (-not $st.KernelOk -and -not $st.BridgeProc -and -not $st.Launcher) {
    if ($script:seenRunning) {
      $script:seenRunning = $false
      Write-Log '鲸鲸已全部停止，托盘保留（等待再次启动）'
    }
  }
})
$script:timer.Start()

Write-Log ('托盘启动 pid=' + $PID)
[System.Windows.Forms.Application]::Run()

$script:timer.Stop()
$tray.Visible = $false
$tray.Dispose()
