@echo off
if not "%~1"=="__inner" (
    cmd /c ""%~f0" __inner"
    echo.
    if not defined HERMES_UPDATER_NO_PAUSE (echo Pulsa una tecla para cerrar... & pause >nul)
    exit /b
)
chcp 65001 >nul
setlocal EnableExtensions EnableDelayedExpansion

rem ============================================================
rem Actualizador de Basalt para la caja de Raúl (Windows)
rem Repo: https://github.com/jesdga95/basalt  (fork de Strata para
rem   Qwen3.8-Flash-Next + Blackwell, motor de pruebas A/B en :8097)
rem Desde v0.3.2 las releases TRAEN archives Windows x64 (bin, serve,
rem   tools, data; sin libs CUDA ni .venv). Actualizar = descargar el
rem   zip y volcar esas 4 carpetas sobre la instalacion (~1 min).
rem - Opcion 1: descargar el ultimo archive (recomendada).
rem - Opcion 2: actualizar por compilacion (git fetch+reset origin/main
rem   + build.bat; con dec_moe partido desde v0.3.2, ~5 min).
rem - Opcion 3: restaurar bin\ desde el ultimo backup.
rem El menu consulta GitHub al abrir y compara con la version instalada
rem   (marker basalt-release.txt si viene de archive; si no, CMakeLists).
rem Se niega a tocar nada con basalt.exe en ejecucion (mismo motor que
rem   sirve el perfil "basalt" via start-cocobot.cmd).
rem Requisitos del archive (ya cumplidos en esta caja desde la build
rem   08/11): driver R580+ y CUDA 13 runtime (cudart/cuBLAS) en PATH.
rem HERMES_UPDATER_CHOICE=1|2|3 automatiza sin preguntas (camino Cocobot).
rem HERMES_UPDATER_FORCE=1 anula el auto-cancel "misma version" (marker o CMakeLists
rem   que mienten tras un build fallido: el arbol puede estar en main y el binario viejo).
rem Las DLL de FFmpeg para video (av*.dll/sw*.dll) no las trae el archive:
rem   tras volcar el archive se restauran desde backup-bin\ y se avisa si
rem   faltan (si no, el motor arranca con "video off, no FFmpeg libraries").
rem ============================================================

set "BASALT_DIR=E:\Workspace\Openclaw\basalt"
set "GITW=wsl -e git -C /mnt/e/Workspace/Openclaw/basalt"

set "INSTALLED=desconocida"
set "INSTALLED_CMP="
if exist "%BASALT_DIR%\basalt-release.txt" (
    set /p RELEASE_TAG=<"%BASALT_DIR%\basalt-release.txt"
    set "INSTALLED=!RELEASE_TAG! (archive)"
    set "INSTALLED_CMP=!RELEASE_TAG!"
) else (
    for /f "tokens=3" %%v in ('findstr /b /c:"project(basalt VERSION" "%BASALT_DIR%\CMakeLists.txt"') do (
        set "INSTALLED=%%v (fuente)"
        set "INSTALLED_CMP=v%%v"
    )
)

set "LATEST="
set "DLURL="
for /f "usebackq delims=" %%t in (`wsl -e python3 -c "import urllib.request,json;r=json.load(urllib.request.urlopen('https://api.github.com/repos/jesdga95/basalt/releases/latest',timeout=20));a=[x['browser_download_url'] for x in r['assets'] if x['name'].endswith('-windows-x64.zip')];print(r['tag_name']+chr(124)+(a[0] if a else ''))"`) do for /f "tokens=1,* delims=|" %%x in ("%%t") do (set "LATEST=%%x"&set "DLURL=%%y")
if not defined LATEST set "LATEST=(sin respuesta de GitHub)"

echo.
echo ============================================================
echo          ACTUALIZADOR DE BASALT ^(jesdga95/basalt^)
echo ============================================================
echo   Version instalada:    %INSTALLED%
echo   Ultima release GitHub: %LATEST%
if defined DLURL (echo   Archive Windows x64:   disponible) else (if not "%LATEST%"=="(sin respuesta de GitHub)" echo   Archive Windows x64:   NO en esta release -^> usa [2])
if not "%INSTALLED_CMP%"=="" if /i "%LATEST%"=="%INSTALLED_CMP%" (
    echo   ^(coincide con la instalada^)
) else (
    echo   ^(^>^>^> HAY NOVEDADES ^<^<^<
)
echo.
echo   [1] Descargar ultimo archive ^(recomendado, ~1 min^)
echo   [2] Actualizar por compilacion ^(git + build^)
echo   [3] Restaurar bin\ desde el ultimo backup
echo   [0] Salir
echo.
set "CHOICE=%HERMES_UPDATER_CHOICE%"
if not defined CHOICE set /p CHOICE=Opcion [0-3]: 
if "%CHOICE%"=="0" exit /b 0
if "%CHOICE%"=="3" goto restaurar
if "%CHOICE%"=="2" goto compilar
if not "%CHOICE%"=="1" exit /b 0

rem ---------- opcion 1: archive ----------
if not defined DLURL (
    echo La ultima release no trae archive Windows x64. Usa [2] ^(compilar^).
    exit /b 1
)
if /i not "%LATEST%"=="%INSTALLED_CMP%" goto archivodeploy
if defined HERMES_UPDATER_CHOICE (
    echo [auto] Misma version que la instalada. Cancelado.
    exit /b 0
)
set "CONF="
set /p CONF=Es la misma version instalada. Continuar de todas formas? [s/N]: 
if /i "!CONF!"=="s" goto archivodeploy
if /i "!CONF!"=="y" goto archivodeploy
echo Cancelado.
exit /b 0

:archivodeploy
call :asegurar_parado || exit /b 1
where cudart64_13.dll >nul 2>&1 || where cudart64*.dll >nul 2>&1 || echo AVISO: no se ve el CUDA 13 runtime en PATH; si basalt no arranca, revisa las libs cudart/cuBLAS.
set "ZIP=%TEMP%\basalt-%LATEST%-windows-x64.zip"
set "EXDIR=%TEMP%\basalt-%LATEST%-x64"
echo.
echo Descargando %LATEST% ^(archive Windows x64^)...
powershell -NoProfile -Command "Invoke-WebRequest -UseBasicParsing -Uri '%DLURL%' -OutFile '%ZIP%'"
if errorlevel 1 (echo FALLO: descarga. Nada cambiado. & exit /b 1)
rmdir /s /q "%EXDIR%" >nul 2>&1
powershell -NoProfile -Command "Expand-Archive -LiteralPath '%ZIP%' -DestinationPath '%EXDIR%'"
if errorlevel 1 (echo FALLO: descomprimir %ZIP%. Nada cambiado. & exit /b 1)
set "ROOT=%EXDIR%"
if not exist "%ROOT%\bin\basalt.exe" for /d %%d in ("%EXDIR%\*") do if exist "%%d\bin\basalt.exe" set "ROOT=%%d"
if not exist "%ROOT%\bin\basalt.exe" (echo FALLO: el archive no trae bin\basalt.exe. Nada cambiado. & exit /b 1)
echo Respaldo del bin actual en backup-bin\...
if not exist "%BASALT_DIR%\backup-bin" mkdir "%BASALT_DIR%\backup-bin"
xcopy /e /i /y "%BASALT_DIR%\bin\*" "%BASALT_DIR%\backup-bin\" >nul
for /f "usebackq delims=" %%h in (`%GITW% rev-parse HEAD 2^>nul`) do echo %%h> "%BASALT_DIR%\basalt-previous-sha.txt"
echo Volcando bin, serve, tools y data desde el archive...
robocopy "%ROOT%\bin"  "%BASALT_DIR%\bin"   /MIR /NFL /NDL /NJH /NJS
if %ERRORLEVEL% GEQ 8 (echo FALLO al volcar bin\. bin anterior en backup-bin\. & exit /b 1)
robocopy "%ROOT%\serve" "%BASALT_DIR%\serve" /MIR /NFL /NDL /NJH /NJS
if %ERRORLEVEL% GEQ 8 (echo FALLO al volcar serve\. & exit /b 1)
robocopy "%ROOT%\tools" "%BASALT_DIR%\tools" /MIR /NFL /NDL /NJH /NJS
if %ERRORLEVEL% GEQ 8 (echo FALLO al volcar tools\. & exit /b 1)
robocopy "%ROOT%\data"  "%BASALT_DIR%\data"  /MIR /NFL /NDL /NJH /NJS
if %ERRORLEVEL% GEQ 8 (echo FALLO al volcar data\. & exit /b 1)
if exist "%ROOT%\requirements.txt" copy /y "%ROOT%\requirements.txt" "%BASALT_DIR%\requirements.txt" >nul

rem Las libs FFmpeg para video (av*.dll, sw*.dll) NO vienen en el archive
rem y robocopy /MIR las borra de bin\: restaurarlas desde backup-bin\ si el
rem bin previo las tenia. Sin ellas el motor arranca con "video off".
dir /b "%BASALT_DIR%\bin\avformat-*.dll" >nul 2>&1 || (
    echo Restaurando libs FFmpeg desde backup-bin\...
    xcopy /y "%BASALT_DIR%\backup-bin\av*.dll" "%BASALT_DIR%\bin\" >nul 2>&1
    xcopy /y "%BASALT_DIR%\backup-bin\sw*.dll" "%BASALT_DIR%\bin\" >nul 2>&1
)
dir /b "%BASALT_DIR%\bin\avformat-*.dll" >nul 2>&1 && echo OK: libs FFmpeg en bin\ - video ON al arrancar. || echo AVISO: bin\ sin libs FFmpeg - video OFF. Copia a bin\ un build shared de gyan.dev o BtbN.
> "%BASALT_DIR%\basalt-release.txt" echo %LATEST%
echo.
echo Instalado %LATEST% desde archive. basalt_config.json y models\ NO se han tocado.
echo OJO: si las requirements de serve cambiaron, instala los nuevos paquetes en el interprete que usa el servidor.
goto :eof

rem ---------- opcion 2: compilar ----------
:compilar
call :asegurar_parado || exit /b 1
if /i "%LATEST%"=="%INSTALLED_CMP%" if not defined HERMES_UPDATER_FORCE if defined HERMES_UPDATER_CHOICE (
    echo [auto] Misma version que la instalada. Cancelado.
    exit /b 0
)
echo.
echo Preparando... (git fetch + reset --hard a origin/main + build completo)
for /f "usebackq delims=" %%h in (`%GITW% rev-parse HEAD`) do set "OLDSHA=%%h"
if not exist "%BASALT_DIR%\backup-bin" mkdir "%BASALT_DIR%\backup-bin"
xcopy /e /i /y "%BASALT_DIR%\bin\*" "%BASALT_DIR%\backup-bin\" >nul
echo %OLDSHA%> "%BASALT_DIR%\basalt-previous-sha.txt"
echo !OLDSHA! guardado en basalt-previous-sha.txt; bin\ respaldado en backup-bin\
%GITW% fetch --depth 1 origin
if errorlevel 1 (echo FALLO: git fetch. Nada cambiado. & exit /b 1)
%GITW% reset --hard origin/main
if errorlevel 1 (echo FALLO: git reset. bin\ sigue respaldado. & exit /b 1)
call "%BASALT_DIR%\win-tools\build.bat"
if errorlevel 1 (
    echo.
    echo FALLO de compilacion con la version nueva.
    echo Para volver atras: %GITW: =% reset --hard !OLDSHA!  y vuelve a ejecutar esto.
    echo (bin\ anterior en backup-bin\^)
    exit /b 1
)
del "%BASALT_DIR%\basalt-release.txt" >nul 2>&1
echo.
echo Compilado. Version ahora:
findstr /b /c:"project(basalt VERSION" "%BASALT_DIR%\CMakeLists.txt"
goto :eof

rem ---------- opcion 3: restaurar ----------
:restaurar
if not exist "%BASALT_DIR%\backup-bin\basalt.exe" (echo No hay backup util en backup-bin\. & exit /b 1)
call :asegurar_parado || exit /b 1
xcopy /e /i /y "%BASALT_DIR%\backup-bin\*" "%BASALT_DIR%\bin\" >nul
echo bin\ restaurado desde backup-bin\.
echo (si despues instalaste un archive, serve\ puede seguir nuevo: volcalo otra vez con [1] tras restaurar bin)
goto :eof

:asegurar_parado
tasklist /FI "IMAGENAME eq basalt.exe" 2>NUL | find /I "basalt.exe" >NUL && (
    echo basalt.exe esta en ejecucion. Deten el motor ^(o cambia el perfil^) antes de actualizar.
    exit /b 1
)
exit /b 0
