@echo off
powershell.exe -Sta -ExecutionPolicy Bypass -NoProfile -File "%~dp0Run-GameAndMod.ps1" -WaitOnFailure %*
