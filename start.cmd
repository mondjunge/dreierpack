@echo off
rem Double-click to start everything. The window stays open as the live view;
rem Q closes it and the services keep running, X stops them and closes it.
call "%~dp0dp.cmd" start
if errorlevel 1 pause
