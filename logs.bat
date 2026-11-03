@echo off
rem Muestra los errores y avisos de CarLine:
rem  1) carline.log, el log de la app (errores con detalle, datos del auto, tiempos de la linea).
rem  2) Las lineas de CarLine en el log de CSP. Ahi aparecen los errores que impiden que la app cargue
rem     (por ejemplo, de sintaxis), que pasan antes de que la app pueda escribir su propio log.

setlocal
set "APP=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\apps\lua\CarLine"
set "CSPLOG=%USERPROFILE%\Documents\Assetto Corsa\logs\custom_shaders_patch.log"

echo ===== carline.log =====
if exist "%APP%\carline.log" (
    powershell -NoProfile -Command "Get-Content -LiteralPath '%APP%\carline.log' -Tail 60"
) else (
    echo ^(todavia no hay; se crea con el primer aviso^)
)
echo.
echo ===== custom_shaders_patch.log (ultima sesion, lineas de CarLine) =====
if exist "%CSPLOG%" (
    findstr /i /c:"CarLine" "%CSPLOG%"
) else (
    echo ^(no encontre el log de CSP^)
)
