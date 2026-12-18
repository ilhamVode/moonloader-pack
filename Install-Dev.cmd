@echo off
setlocal
set "TARGET=%~1"
if not defined TARGET set /p "TARGET=Path to your moonloader folder: "
set "TARGET=%TARGET:"=%"
if not exist "%TARGET%\lib\moonloader.lua" (echo MoonLoader not found. & pause & exit /b 1)
if exist "%TARGET%\modio_mirror.lua" (
  findstr /C:"Modio Manager Dev" /C:"Modio Mirror" "%TARGET%\modio_mirror.lua" >nul || (echo Another script uses this name. & pause & exit /b 1)
)
copy /y "%~dp0modio_manager.lua" "%TARGET%\modio_mirror.lua" >nul || exit /b 1
echo Installed. Start the game and open /modiom after setup finishes.
if "%~1"=="" pause
