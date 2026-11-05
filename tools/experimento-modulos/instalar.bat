@echo off
rem Instala la app de experimento CarLineExp en el juego (apps\lua\CarLineExp), al lado de CarLine.
rem Para borrarla despues: carpeta apps\lua\CarLineExp.
setlocal
set "SRC=%~dp0CarLineExp"
set "DST=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\apps\lua\CarLineExp"
if not exist "%DST%" mkdir "%DST%"
for %%f in ("%SRC%\*.lua" "%SRC%\*.ini") do copy /y "%%f" "%DST%" >nul
for %%d in (ui cl_ui) do (
    if not exist "%DST%\%%d" mkdir "%DST%\%%d"
    for %%f in ("%SRC%\%%d\*.lua") do copy /y "%%f" "%DST%\%%d" >nul
)
echo Instalado en %DST%
