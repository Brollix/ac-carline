@echo off
rem Installs the CarLineExp experiment app in the game (apps\lua\CarLineExp), next to CarLine.
rem To remove it afterwards: delete the folder apps\lua\CarLineExp.
setlocal
set "SRC=%~dp0CarLineExp"
set "DST=C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\apps\lua\CarLineExp"
if not exist "%DST%" mkdir "%DST%"
for %%f in ("%SRC%\*.lua" "%SRC%\*.ini") do copy /y "%%f" "%DST%" >nul
for %%d in (ui cl_ui) do (
    if not exist "%DST%\%%d" mkdir "%DST%\%%d"
    for %%f in ("%SRC%\%%d\*.lua") do copy /y "%%f" "%DST%\%%d" >nul
)
echo Installed in %DST%
