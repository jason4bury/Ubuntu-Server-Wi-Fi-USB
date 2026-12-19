@echo off
rem Ubuntu Server Wi-Fi USB - double-click to start it.
rem Each time, this makes (or refreshes) the Ubuntu Server Wi-Fi USB shortcut in this folder and in the Start menu,
rem then starts Ubuntu Server Wi-Fi USB from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Ubuntu Server Wi-Fi USB without a console window.
rem The execution-policy bypass applies to Ubuntu Server Wi-Fi USB's own run only; no Windows settings are changed.
rem If Ubuntu Server Wi-Fi USB doesn't open, run   "Ubuntu Server Wi-Fi USB.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Ubuntu-Server-Wi-Fi-USB.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-UbuntuServerWiFiUSBShortcut.ps1" -Launch
if errorlevel 1 pause
