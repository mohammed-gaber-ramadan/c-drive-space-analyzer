@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0C-Drive-Space-Analyzer-UI.ps1"
if errorlevel 1 pause
