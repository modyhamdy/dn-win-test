@echo off
chcp 65001 >nul
rem One double-click: real engine plus screenshots, under a 60 second watchdog.
rem Read only: writes only inside the out folder, changes no service.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0MedKit-UiProof.ps1" %*
echo.
echo Done. Look in the "out" folder next to this file.
pause
