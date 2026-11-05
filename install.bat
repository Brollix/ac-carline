@echo off
rem Copia la app al Assetto Corsa. Cerrar el juego antes (o reiniciar la sesion para que la recargue).
rem Conserva lo aprendido (learn_*.txt, calib_*.txt) que ya este en la carpeta del juego.

setlocal
set "SRC=%~dp0app\CarLine"
set "DST=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\apps\lua\CarLine"

if not exist "%DST%" mkdir "%DST%"
for %%f in ("%SRC%\*.lua" "%SRC%\*.ini" "%SRC%\*.png" "%SRC%\*.txt") do copy /y "%%f" "%DST%" >nul
rem the ui\ subfolder (window modules); data\ is never touched: that is where what was learned lives
if exist "%SRC%\ui\*.lua" (
    if not exist "%DST%\ui" mkdir "%DST%\ui"
    for %%f in ("%SRC%\ui\*.lua") do copy /y "%%f" "%DST%\ui" >nul
)
echo Instalado en %DST%
