@echo off
rem Quick LAN Share - double-click to start it.
rem Each time, this makes (or refreshes) the Quick LAN Share shortcut in this folder and in the Start menu,
rem then starts Quick LAN Share from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Quick LAN Share without a console window.
rem The execution-policy bypass applies to Quick LAN Share's own run only; no Windows settings are changed.
rem If Quick LAN Share doesn't open, run   "Quick LAN Share.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Quick-LAN-Share.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-QuickLANShareShortcut.ps1" -Launch
if errorlevel 1 pause
