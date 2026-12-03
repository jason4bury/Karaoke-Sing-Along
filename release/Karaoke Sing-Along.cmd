@echo off
rem Karaoke Sing-Along - double-click to start it.
rem Each time, this makes (or refreshes) the Karaoke Sing-Along shortcut in this folder and in the Start menu,
rem then starts Karaoke Sing-Along from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Karaoke Sing-Along without a console window.
rem The execution-policy bypass applies to Karaoke Sing-Along's own run only; no Windows settings are changed.
rem If Karaoke Sing-Along doesn't open, run   "Karaoke Sing-Along.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Karaoke-Sing-Along.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-KaraokeSingAlongShortcut.ps1" -Launch
if errorlevel 1 pause
