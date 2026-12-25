@echo off
setlocal

set "SRC_DIR=%~dp0"
set "INSTALL_DIR=%LOCALAPPDATA%\LogiSwitch"
set "OUT_EXE=%INSTALL_DIR%\LogiSwitch.exe"

set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"

if not exist "%CSC%" (
    echo [ERROR] Built-in .NET Framework 4.x compiler csc.exe was not found.
    pause
    exit /b 1
)

set "ICON_FILE="
if exist "%SRC_DIR%icon.ico" set "ICON_FILE=%SRC_DIR%icon.ico"
if not defined ICON_FILE if exist "%SRC_DIR%..\assets\icon.ico" set "ICON_FILE=%SRC_DIR%..\assets\icon.ico"

echo [1/4] Stopping existing LogiSwitch process (if running)...
taskkill /F /IM LogiSwitch.exe >nul 2>nul

echo [2/4] Compiling native LogiSwitch.exe from C# sources (zero dependencies)...
if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%"
if defined ICON_FILE (
    "%CSC%" /nologo /optimize+ /target:winexe /codepage:65001 /win32icon:"%ICON_FILE%" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll /out:"%OUT_EXE%" "%SRC_DIR%src\AppLog.cs" "%SRC_DIR%src\Native.cs" "%SRC_DIR%src\HidPP.cs" "%SRC_DIR%src\InterruptWatcher.cs" "%SRC_DIR%src\Config.cs" "%SRC_DIR%src\TrayApp.cs" "%SRC_DIR%src\Program.cs"
) else (
    "%CSC%" /nologo /optimize+ /target:winexe /codepage:65001 /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll /out:"%OUT_EXE%" "%SRC_DIR%src\AppLog.cs" "%SRC_DIR%src\Native.cs" "%SRC_DIR%src\HidPP.cs" "%SRC_DIR%src\InterruptWatcher.cs" "%SRC_DIR%src\Config.cs" "%SRC_DIR%src\TrayApp.cs" "%SRC_DIR%src\Program.cs"
)
if errorlevel 1 (
    echo [ERROR] Compilation failed. See errors above.
    pause
    exit /b 1
)

if not exist "%INSTALL_DIR%\config.json" copy /Y "%SRC_DIR%config.example.json" "%INSTALL_DIR%\config.json" >nul

echo [3/4] Enabling startup on login (HKCU Run, no admin required)...
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v "LogiSwitch" /t REG_SZ /d "\"%OUT_EXE%\"" /f >nul

echo [4/4] Launching LogiSwitch in the system tray...
start "" "%OUT_EXE%"

echo.
echo ============================================================
echo   LogiSwitch installed and running in the system tray!
echo   Binary : %OUT_EXE%
echo   Config : %INSTALL_DIR%\config.json
echo   Default: Ctrl+Alt+` (or Ctrl+Alt+2) switches to Channel 2
echo            Edit config.json via the tray menu to match your channels.
echo ============================================================
echo.
pause
