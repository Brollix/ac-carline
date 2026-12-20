@echo off
rem Shows CarLine's errors and warnings:
rem  1) carline.log, the app's log (errors in detail, car data, line timings).
rem  2) CarLine's lines in CSP's log. That is where the errors that stop the app from loading show up
rem     (syntax errors, for example), because they happen before the app can write its own log.

setlocal
set "APP=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\apps\lua\CarLine"
set "CSPLOG=%USERPROFILE%\Documents\Assetto Corsa\logs\custom_shaders_patch.log"

echo ===== carline.log =====
if exist "%APP%\carline.log" (
    powershell -NoProfile -Command "Get-Content -LiteralPath '%APP%\carline.log' -Tail 60"
) else (
    echo ^(none yet; it is created with the first warning^)
)
echo.
echo ===== custom_shaders_patch.log (last session, CarLine lines) =====
if exist "%CSPLOG%" (
    findstr /i /c:"CarLine" "%CSPLOG%"
) else (
    echo ^(CSP's log was not found^)
)
