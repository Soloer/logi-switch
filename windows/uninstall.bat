@echo off
setlocal

echo Stopping LogiSwitch and removing startup entry...
taskkill /F /IM LogiSwitch.exe >nul 2>nul
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v "LogiSwitch" /f >nul 2>nul

echo.
echo LogiSwitch has been stopped and removed from Windows startup.
echo To remove the binary, config, and logs completely, delete:
echo   %LOCALAPPDATA%\LogiSwitch
echo.
pause
