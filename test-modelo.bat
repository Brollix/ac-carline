@echo off
rem Tests the car model (app\CarLine\carmodel.lua) without opening the game.
rem Usage: test-modelo.bat                    -> all the race cars
rem        test-modelo.bat f1_2025_a525 ks_mazda_miata   -> those cars
rem        test-modelo.bat raw ks_mazda_miata tyres.ini   -> shows a data file of the car

setlocal
set "ROOT=%~dp0"
set "CARS=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\cars"
if not defined CM_SRC set "CM_SRC=%USERPROFILE%\ac-contentmanager"
set "LIBS=%CM_SRC%\actools\AcManager\bin\x86\Release"
set "OUT=%ROOT%tools\bin"

if not exist "%LIBS%\AcTools.dll" (
    echo The Content Manager DLLs are missing: run %CM_SRC%\build.bat once ^(set CM_SRC if Content Manager is elsewhere^).
    exit /b 1
)

if not exist "%OUT%" mkdir "%OUT%"
for %%f in (AcTools.dll AcTools.AcdEncryption.dll MoonSharp.Interpreter.dll Newtonsoft.Json.dll JetBrains.Annotations.dll) do (
    if exist "%LIBS%\%%f" copy /y "%LIBS%\%%f" "%OUT%" >nul
)
"%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe" -nologo -platform:x86 -out:"%OUT%\CarModelTester.exe" -r:"%OUT%\AcTools.dll" -r:"%OUT%\AcTools.AcdEncryption.dll" -r:"%OUT%\MoonSharp.Interpreter.dll" "%ROOT%tools\CarModelTester.cs" "%ROOT%tools\LuaLimits.cs" || exit /b 1

"%OUT%\CarModelTester.exe" "%ROOT%app\CarLine" "%CARS%" %*
