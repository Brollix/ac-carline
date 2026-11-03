@echo off
rem Prueba el modelo del auto (app\CarLine\carmodel.lua) sin abrir el juego.
rem Uso: test-modelo.bat                      -> todos los autos de carrera
rem      test-modelo.bat f1_2025_a525 ks_mazda_miata   -> esos autos
rem      test-modelo.bat raw ks_mazda_miata tyres.ini   -> muestra un archivo de datos del auto

setlocal
set "ROOT=%~dp0"
set "CARS=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\cars"
set "LIBS=C:\Users\agusb\ac-contentmanager\actools\AcManager\bin\x86\Release"
set "OUT=%ROOT%tools\bin"

if not exist "%LIBS%\AcTools.dll" (
    echo Faltan las DLLs de Content Manager: correr C:\Users\agusb\ac-contentmanager\build.bat una vez.
    exit /b 1
)

if not exist "%OUT%" mkdir "%OUT%"
for %%f in (AcTools.dll AcTools.AcdEncryption.dll MoonSharp.Interpreter.dll Newtonsoft.Json.dll JetBrains.Annotations.dll) do (
    if exist "%LIBS%\%%f" copy /y "%LIBS%\%%f" "%OUT%" >nul
)
"%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe" -nologo -platform:x86 -out:"%OUT%\CarModelTester.exe" -r:"%OUT%\AcTools.dll" -r:"%OUT%\AcTools.AcdEncryption.dll" -r:"%OUT%\MoonSharp.Interpreter.dll" "%ROOT%tools\CarModelTester.cs" "%ROOT%tools\LuaLimits.cs" || exit /b 1

"%OUT%\CarModelTester.exe" "%ROOT%app\CarLine" "%CARS%" %*
