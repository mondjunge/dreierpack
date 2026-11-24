@echo off
rem Double-click to stop everything.
call "%~dp0dp.cmd" stop
if errorlevel 1 (pause) else (timeout /t 2 >nul)
