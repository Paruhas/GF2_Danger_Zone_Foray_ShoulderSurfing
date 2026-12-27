@echo off
powershell.exe -Sta -NoProfile -ExecutionPolicy Bypass -File "%~dp0Attach-Mod.ps1" %*
pause
