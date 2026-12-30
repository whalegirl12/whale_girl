' Silent launcher for the resident whale tray icon.
' window style 0 => the powershell process is created hidden from the start,
' so it never shows a console window nor a taskbar button.
Option Explicit
Dim sh, fso, base, cmd
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
base = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" _
    & " -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " _
    & """" & base & "\whale-tray.ps1" & """"
sh.Run cmd, 0, False
