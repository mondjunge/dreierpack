@echo off
rem dreierpack launcher: "dp start", "dp stop", "dp help" ...
setlocal
set "PS=powershell"
where pwsh >nul 2>nul && set "PS=pwsh"
%PS% -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0dreierpack.ps1" %*
exit /b %ERRORLEVEL%
