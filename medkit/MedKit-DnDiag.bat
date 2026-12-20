@echo off
chcp 65001 >nul
setlocal
set "HERE=%~dp0"
set "SCRIPT=%HERE%MedKit.ps1"
if not exist "%SCRIPT%" (
  echo MedKit.ps1 is missing next to this file.
  pause
  exit /b 1
)
net session >nul 2>&1
if errorlevel 1 (
  echo Requesting administrator rights...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -NoExit -File "%SCRIPT%" -DnDiag -OutDir "%HERE%dn-diag" %*
