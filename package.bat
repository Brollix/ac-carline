@echo off
rem Arma el zip para distribuir en dist\CarLine-v<version>.zip, con la estructura apps\lua\CarLine
rem que Content Manager instala arrastrando el zip. La version sale de app\CarLine\manifest.ini.

setlocal
set "ROOT=%~dp0"
set "VERSION="
for /f "tokens=2 delims==" %%v in ('findstr /b /c:"VERSION" "%ROOT%app\CarLine\manifest.ini"') do set "VERSION=%%v"
set "VERSION=%VERSION: =%"
if "%VERSION%"=="" (
    echo No encontre VERSION en manifest.ini
    exit /b 1
)

set "STAGE=%ROOT%dist\stage"
set "ZIP=%ROOT%dist\CarLine-v%VERSION%.zip"
if exist "%STAGE%" rmdir /s /q "%STAGE%"
mkdir "%STAGE%\apps\lua\CarLine"
for %%f in ("%ROOT%app\CarLine\*.lua" "%ROOT%app\CarLine\*.ini" "%ROOT%app\CarLine\*.png" "%ROOT%app\CarLine\README.txt" "%ROOT%app\CarLine\LICENSE.txt") do copy /y "%%f" "%STAGE%\apps\lua\CarLine" >nul

rem la subcarpeta ui\ va en el zip; data\ nunca (lo guardado es de cada uno)
if exist "%ROOT%app\CarLine\ui\*.lua" (
    mkdir "%STAGE%\apps\lua\CarLine\ui"
    for %%f in ("%ROOT%app\CarLine\ui\*.lua") do copy /y "%%f" "%STAGE%\apps\lua\CarLine\ui" >nul
)

if exist "%ZIP%" del "%ZIP%"
rem el tar de Windows (el de Git no sabe hacer zip y confunde "C:" con un servidor)
"%WINDIR%\System32\tar.exe" -a -c -f "%ZIP%" -C "%STAGE%" apps || exit /b 1
rmdir /s /q "%STAGE%"
echo Listo: %ZIP%
