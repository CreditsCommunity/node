@echo off
rem Updates the node in this folder to the latest community release, keeping its configuration:
rem double-click it, or run "update.bat --check", "update.bat --yes", "update.bat --rollback" (the
rem options are listed at the top of update.ps1, next to this file).
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0update.ps1" %*
set "RC=%ERRORLEVEL%"
rem a double-clicked window stays open to show the result
echo.
if "%~1"=="" pause
exit /b %RC%
