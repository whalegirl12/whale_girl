# 鲸鲸启动器入口：点「鲸鲸」时先把托盘图标挂上，再打开启动器
# 效果和正常程序一致——程序起来，通知区就有图标；程序全退出，图标跟着消失
# 快捷方式指向本脚本：powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File whale-launch.ps1

$ErrorActionPreference = 'SilentlyContinue'
# 本脚本放在 <鲸鲸安装目录>\tools\ 下，上一级就是安装目录（不再写死路径）
$Root = Split-Path -Parent $PSScriptRoot
$Exe  = Join-Path $Root 'WhaleLauncher.exe'
$Tray = Join-Path $Root 'tools\whale-tray.ps1'

Add-Type -Namespace Wing -Name Api -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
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

# 1. 托盘没在跑就挂上（脚本内部有单实例保护，重复起会自己退出）
$trayProcs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*whale-tray.ps1*' })
if ($trayProcs.Count -eq 0) {
  Start-Process -FilePath 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' `
    -ArgumentList '-STA','-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"' + $Tray + '"') `
    -WindowStyle Hidden
  Start-Sleep -Milliseconds 600
}

# 2. 启动器开着就拉到前台，没开就启动
$procs = @(Get-Process -Name WhaleLauncher -ErrorAction SilentlyContinue)
$h = [IntPtr]::Zero
foreach ($p in $procs) { if ($p.MainWindowHandle -ne 0) { $h = $p.MainWindowHandle; break } }
if ($h -eq [IntPtr]::Zero) {
  # 「最小化到后台」隐藏进托盘后 MainWindowHandle 是 0，按进程枚举顶层窗口找它
  foreach ($p in $procs) { $h = [WhaleWin]::FindLauncherWindow($p.Id); if ($h -ne [IntPtr]::Zero) { break } }
}
if ($h -ne [IntPtr]::Zero) {
  [Wing.Api]::ShowWindow($h, 9) | Out-Null
  [Wing.Api]::SetForegroundWindow($h) | Out-Null
} else {
  Start-Process -FilePath $Exe -WorkingDirectory $Root
}
