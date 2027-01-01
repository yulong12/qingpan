@echo off
set PS=powershell.exe
where pwsh.exe >nul 2>nul && set PS=pwsh.exe
%PS% -NoProfile -File "%~dp0tests\visual\suite.ps1"
if errorlevel 1 (pause) else (start "" "%~dp0..\dist\android-visual\index.html")

