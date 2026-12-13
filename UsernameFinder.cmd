@echo off
REM Double-click this, or run it from PowerShell / Command Prompt:  .\UsernameFinder.cmd coral
REM It runs UsernameFinder.ps1 without needing to change PowerShell's script settings.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0UsernameFinder.ps1" %*
if "%~1"=="" pause
