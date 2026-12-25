@echo off
setlocal
cd /d "%~dp0" || exit /b 1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows-install.ps1" %*
set "WHALE_EXIT=%ERRORLEVEL%"
pause
exit /b %WHALE_EXIT%
