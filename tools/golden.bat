@echo off
rem Foto dorada: corre el smoke en 4 escenarios y compara la salida (normalizada, sin horas ni duraciones)
rem con la referencia guardada en tools\golden\. Una etapa de la modularizacion no debe cambiar ni una linea.
rem Uso: tools\golden.bat            compara contra la foto dorada (falla si hay diferencias)
rem      tools\golden.bat update     guarda la salida actual como foto dorada (solo si el cambio de comportamiento es a proposito)
rem      tools\golden.bat perf       microbenchmark de update y draw3D (3 rondas de 1500 cuadros, mejor ronda)
rem Escenarios: solo (un auto), car2 (otro auto, 3 marcadores), wet (agua que cambia a mitad + prueba del borde), probe (sonda + otros autos).

setlocal
set "ROOT=%~dp0.."
set "CARS=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\cars"
set "EXE=%ROOT%\tools\bin\CarModelTester.exe"
set "GOLD=%ROOT%\tools\golden"
set "OUT=%TEMP%\carline-golden"

rem compila el probador y revisa sintaxis y limites; si esto falla no tiene sentido seguir
call "%ROOT%\test-modelo.bat" check || exit /b 1

if /i "%~1"=="perf" (
    set CARLINE_PERF=1
    "%EXE%" "%ROOT%\app\CarLine" "%CARS%" smoke ks_mazda_miata | findstr /b "PERF OK Lua"
    exit /b 0
)

if not exist "%OUT%" mkdir "%OUT%"
if not exist "%GOLD%" mkdir "%GOLD%"
del /q "%OUT%\*" 2>nul

rem los cuatro escenarios en paralelo (cada uno tarda ~1 minuto); cada proceso hereda las variables del momento
set "CARLINE_MARKS="
set "CARLINE_WET="
set "CARLINE_WET_LATER="
set "CARLINE_EDGE="
set "CARLINE_PROBE="
set "CARLINE_CARS="
call :launch solo ks_mazda_miata
set CARLINE_MARKS=3
call :launch car2 f1_2025_rb21B
set "CARLINE_MARKS="
set CARLINE_WET=0.8
set CARLINE_WET_LATER=0.2
set CARLINE_EDGE=1
call :launch wet ks_mazda_miata
set "CARLINE_WET="
set "CARLINE_WET_LATER="
set "CARLINE_EDGE="
set CARLINE_PROBE=1
set CARLINE_CARS=2
call :launch probe ks_mazda_miata
set "CARLINE_PROBE="
set "CARLINE_CARS="

:wait
if not exist "%OUT%\solo.done" goto :sleep
if not exist "%OUT%\car2.done" goto :sleep
if not exist "%OUT%\wet.done" goto :sleep
if not exist "%OUT%\probe.done" goto :sleep
goto :compare
:sleep
ping -n 3 127.0.0.1 >nul
goto :wait

:compare
set "BAD=0"
for %%n in (solo car2 wet probe) do (
    if /i "%~1"=="update" (
        copy /y "%OUT%\%%n.txt" "%GOLD%\%%n.txt" >nul
        echo guardado  %%n
    ) else (
        fc "%GOLD%\%%n.txt" "%OUT%\%%n.txt" >nul && (echo igual     %%n) || (echo DIFERENTE %%n: fc "%GOLD%\%%n.txt" "%OUT%\%%n.txt" & set "BAD=1")
    )
)
rem un smoke que murio con error tampoco es "igual": se nota porque la linea OK falta
for %%n in (solo car2 wet probe) do (
    findstr /b /c:"OK  " "%OUT%\%%n.txt" >nul || (echo FALLO     %%n: no hay linea OK, ver %OUT%\%%n.txt & set "BAD=1")
)
exit /b %BAD%

:launch
rem %1 nombre del escenario, %2 auto
start "" /b cmd /c ""%EXE%" "%ROOT%\app\CarLine" "%CARS%" smoke %2 > "%OUT%\%1.txt" 2>&1 & echo x> "%OUT%\%1.done""
exit /b 0
