@echo off
setlocal
cd /d "%~dp0"
where node.exe >nul 2>&1 || (echo Install Node.js 22.12+ with npm and retry. & pause & exit /b 1)
set "TARGET=%~1"
if not defined TARGET set /p "TARGET=Path to your moonloader folder: "
set "TARGET=%TARGET:"=%"
if not exist "%TARGET%\lib\mimgui\init.lua" (echo Missing moonloader\lib\mimgui. & pause & exit /b 1)
set "RUNTIME=%LOCALAPPDATA%\ModioMirror\runtime"
if not exist "%RUNTIME%" mkdir "%RUNTIME%"
node modio_ui\setup.mjs --check-runtime
if errorlevel 1 (
  copy /y modio_ui\package*.json "%RUNTIME%\" >nul
  pushd "%RUNTIME%" || exit /b 1
  call npm.cmd ci --ignore-scripts --no-fund --no-audit || goto :failed
  node node_modules\electron\install.js || goto :failed
  popd
)
node modio_ui\setup.mjs "%TARGET%" || goto :failed
echo Installed. Open /modiom in game. Restart MoonLoader if needed.
if "%~1"=="" pause
exit /b 0
:failed
echo Setup failed. Check messages above.
pause
exit /b 1
