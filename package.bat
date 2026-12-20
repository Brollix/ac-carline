@echo off
rem Builds the zip to distribute at dist\CarLine-v<version>.zip, with the apps\lua\CarLine structure
rem that Content Manager installs by dragging the zip. The version comes from app\CarLine\manifest.ini.

setlocal
set "ROOT=%~dp0"
set "VERSION="
for /f "tokens=2 delims==" %%v in ('findstr /b /c:"VERSION" "%ROOT%app\CarLine\manifest.ini"') do set "VERSION=%%v"
set "VERSION=%VERSION: =%"
if "%VERSION%"=="" (
    echo VERSION was not found in manifest.ini
    exit /b 1
)

set "STAGE=%ROOT%dist\stage"
set "ZIP=%ROOT%dist\CarLine-v%VERSION%.zip"
if exist "%STAGE%" rmdir /s /q "%STAGE%"
mkdir "%STAGE%\apps\lua\CarLine"
for %%f in ("%ROOT%app\CarLine\*.lua" "%ROOT%app\CarLine\*.ini" "%ROOT%app\CarLine\*.png" "%ROOT%app\CarLine\README.txt" "%ROOT%app\CarLine\LICENSE.txt") do copy /y "%%f" "%STAGE%\apps\lua\CarLine" >nul

rem the ui\ subfolder goes in the zip; data\ never does (what was learned belongs to each user)
if exist "%ROOT%app\CarLine\ui\*.lua" (
    mkdir "%STAGE%\apps\lua\CarLine\ui"
    for %%f in ("%ROOT%app\CarLine\ui\*.lua") do copy /y "%%f" "%STAGE%\apps\lua\CarLine\ui" >nul
)

if exist "%ZIP%" del "%ZIP%"
rem Windows' own tar (Git's cannot make zips and mistakes "C:" for a server)
"%WINDIR%\System32\tar.exe" -a -c -f "%ZIP%" -C "%STAGE%" apps || exit /b 1
rmdir /s /q "%STAGE%"
echo Done: %ZIP%
