@echo off
rem Golden photo: runs the smoke in 4 scenarios and compares the output (normalised: no times or durations)
rem with the reference saved in tools\golden\. A stage of the modularization must not change a single line.
rem Usage: tools\golden.bat            compare with the golden photo (fails if there are differences)
rem        tools\golden.bat update     save the current output as the golden photo (only if a change of behaviour is intended)
rem        tools\golden.bat perf       microbenchmark of update and draw3D (3 rounds of 1500 frames, best round)
rem Scenarios: solo (one car), car2 (another car, 3 markers), wet (water that changes mid-run + edge test), probe (surface probe + other cars),
rem bank (a wavy road and the Line style: the strips must lie on it).

setlocal
set "ROOT=%~dp0.."
set "CARS=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\cars"
set "EXE=%ROOT%\tools\bin\CarModelTester.exe"
set "GOLD=%ROOT%\tools\golden"
set "OUT=%TEMP%\carline-golden"

rem builds the tester and checks syntax and limits; if this fails there is no point going on
call "%ROOT%\test-modelo.bat" check || exit /b 1

if /i "%~1"=="perf" (
    set CARLINE_PERF=1
    "%EXE%" "%ROOT%\app\CarLine" "%CARS%" smoke ks_mazda_miata | findstr /b "PERF OK Lua"
    exit /b 0
)

if not exist "%OUT%" mkdir "%OUT%"
if not exist "%GOLD%" mkdir "%GOLD%"
del /q "%OUT%\*" 2>nul

rem the thirteen scenarios in parallel (each takes ~1 minute); each process inherits the variables of the moment
set "CARLINE_MARKS="
set "CARLINE_WET="
set "CARLINE_WET_LATER="
set "CARLINE_EDGE="
set "CARLINE_PROBE="
set "CARLINE_CARS="
set "CARLINE_BANK="
set "CARLINE_LIFT="
set "CARLINE_CRASH="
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
set CARLINE_BANK=3
call :launch bank ks_mazda_miata
set "CARLINE_BANK="
set CARLINE_LIFT=1
call :launch lift ks_mazda_miata
set "CARLINE_LIFT="
set CARLINE_CRASH=1
call :launch crash ks_mazda_miata
set "CARLINE_CRASH="
set CARLINE_PROTECTED=1
call :launch protected ks_mazda_miata
set "CARLINE_PROTECTED="
set CARLINE_WORKER=1
call :launch worker ks_mazda_miata
set CARLINE_WORKER=dead
call :launch workerdead ks_mazda_miata
set "CARLINE_WORKER="
set CARLINE_AERO=bad
call :launch aerobad ks_mazda_miata
set CARLINE_AERO=good
call :launch aerogood ks_mazda_miata
set CARLINE_AERO=wrong
call :launch aerowrong ks_mazda_miata
set "CARLINE_AERO="

:wait
if not exist "%OUT%\solo.done" goto :sleep
if not exist "%OUT%\car2.done" goto :sleep
if not exist "%OUT%\wet.done" goto :sleep
if not exist "%OUT%\probe.done" goto :sleep
if not exist "%OUT%\bank.done" goto :sleep
if not exist "%OUT%\lift.done" goto :sleep
if not exist "%OUT%\crash.done" goto :sleep
if not exist "%OUT%\protected.done" goto :sleep
if not exist "%OUT%\worker.done" goto :sleep
if not exist "%OUT%\workerdead.done" goto :sleep
if not exist "%OUT%\aerobad.done" goto :sleep
if not exist "%OUT%\aerogood.done" goto :sleep
if not exist "%OUT%\aerowrong.done" goto :sleep
goto :compare
:sleep
ping -n 3 127.0.0.1 >nul
goto :wait

:compare
set "BAD=0"
for %%n in (solo car2 wet probe bank lift crash protected worker workerdead aerobad aerogood aerowrong) do (
    if /i "%~1"=="update" (
        copy /y "%OUT%\%%n.txt" "%GOLD%\%%n.txt" >nul
        echo saved     %%n
    ) else (
        fc "%GOLD%\%%n.txt" "%OUT%\%%n.txt" >nul && (echo same      %%n) || (echo DIFFERENT %%n: fc "%GOLD%\%%n.txt" "%OUT%\%%n.txt" & set "BAD=1")
    )
)
rem a smoke run that died with an error is not "same" either: it shows because the OK line is missing
for %%n in (solo car2 wet probe bank lift crash protected worker workerdead aerobad aerogood aerowrong) do (
    findstr /b /c:"OK  " "%OUT%\%%n.txt" >nul || (echo FAILED    %%n: no OK line, see %OUT%\%%n.txt & set "BAD=1")
)
exit /b %BAD%

:launch
rem %1 scenario name, %2 car
start "" /b cmd /c ""%EXE%" "%ROOT%\app\CarLine" "%CARS%" smoke %2 > "%OUT%\%1.txt" 2>&1 & echo x> "%OUT%\%1.done""
exit /b 0
