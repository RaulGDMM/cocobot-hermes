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
rem Actualizador de Strata NVFP4 para Openclaw/Hermes (Windows)
rem Fork: https://github.com/sergqwer/strata-nvfp4
rem   (el mismo del que sale la build instalada, 0.1.38-nvfp4.2,
rem   usada para cargar Qwen3.8-Flash-Next NVFP4 en :8097)
rem - Opcion 1: instala la ultima release del fork (bundle portable
rem   strata-nvfp4-*-windows-x64.zip, con verificacion SHA-256).
rem   Al abrir el menu ya se consulta GitHub y muestra la ultima release
rem   disponible; si coincide con la instalada, pide confirmacion antes
rem   de descargar nada.
rem - Opcion 2: restaurar desde backup.
rem El zip se DESPLIEGA sobre la carpeta existente (asi lo indica el
rem propio mantenedor): .venv-serve\, pack\, mtp-orca\, config\cocobot.json
rem y start-cocobot.cmd NO estan en el zip y se conservan.
rem OJO: hay un parche local en tools\nvfp4_convert.py (--use-temp-file,
rem evita llenar el disco durante la conversion) que el script reaplica
rem automaticamente tras cada actualizacion.
rem ============================================================

set "STRATA_DIR=E:\Workspace\Openclaw\strata-nvfp4\strata-nvfp4"
set "BACKUP_BASE=E:\Workspace\Openclaw"
set "DOWNLOAD_DIR=%TEMP%\strata-nvfp4-update"
set "RELEASE_API=https://api.github.com/repos/sergqwer/strata-nvfp4/releases/latest"

echo.
echo ============================================================
echo       ACTUALIZADOR DE STRATA NVFP4 ^(sergqwer fork^)
echo ============================================================
echo.

if not exist "%STRATA_DIR%\engine\strata.exe" (
    echo [ERROR] No se encuentra la instalacion de Strata en: %STRATA_DIR%
    call :maybe_pause
    exit /b 1
)

call :print_current_version
echo.
echo [INFO] Consultando ultima release del fork...
call :fetch_latest
if defined LATEST_TAG (
    echo        Ultima release disponible: %LATEST_TAG%
    if not defined CUR_VER (
        echo        ^(No hay version instalada que comparar.^)
    ) else if /i "%TAG_NOV%"=="%CUR_VER%" (
        echo        ^(Es la MISMA que ya tienes instalada: [1] solo la re-instalaria.^)
    ) else (
        echo        ^(NUEVA: ahora mismo tienes la %CUR_VER%.^)
    )
) else (
    echo [WARN] No se pudo consultar GitHub. Se reintentara al elegir [1].
)
echo.
echo [1] Instalar ultima release del fork sergqwer\strata-nvfp4
echo [2] Restaurar desde backup
echo [3] Salir
echo.
if defined HERMES_UPDATER_CHOICE (
    set "OPCION=%HERMES_UPDATER_CHOICE%"
    echo Elige una opcion ^(1/2/3^): !OPCION!
) else (
    set /p "OPCION=Elige una opcion (1/2/3): "
)

if "%OPCION%"=="1" goto :update_release
if "%OPCION%"=="2" goto :restore_menu
if "%OPCION%"=="3" exit /b 0

echo [ERROR] Opcion no valida.
call :maybe_pause
exit /b 1


:update_release
echo.
if defined LATEST_TAG (
    echo [INFO] Release ya consultada al abrir el menu: %LATEST_TAG%
) else (
    echo [INFO] Consultando ultima release del fork...
    call :fetch_latest
)
if not defined LATEST_TAG (
    echo [ERROR] No se pudo obtener la ultima release desde GitHub.
    call :maybe_pause
    exit /b 1
)

echo        Release: %LATEST_TAG%
echo        Asset:   %ZIP_NAME%

if /i not "%TAG_NOV%"=="%CUR_VER%" goto :not_same_ver
echo.
echo [INFO] La version instalada ^(!CUR_VER!^) ya es la ultima release del fork.
if defined HERMES_UPDATER_CHOICE (
    echo        Se re-instalara igualmente ^(despliegue idempotente^).
    goto :not_same_ver
)
set "SIGUE="
set /p "SIGUE=Continuar de todas formas? (s/N): "
if /i "!SIGUE:~0,1!"=="s" goto :not_same_ver
if /i "!SIGUE:~0,1!"=="y" goto :not_same_ver
echo [INFO] Actualizacion cancelada. No se ha cambiado nada.
call :maybe_pause
exit /b 0
:not_same_ver

set "ZIP_PATH=%DOWNLOAD_DIR%\%ZIP_NAME%"
set "EXTRACT_DIR=%DOWNLOAD_DIR%\extracted"

if exist "%DOWNLOAD_DIR%" rd /s /q "%DOWNLOAD_DIR%" >nul 2>&1
mkdir "%DOWNLOAD_DIR%" >nul 2>&1

echo.
echo [INFO] Descargando bundle ^(~400 MB^)...
curl.exe --fail -L -o "%ZIP_PATH%" "https://github.com/sergqwer/strata-nvfp4/releases/download/%LATEST_TAG%/%ZIP_NAME%" --progress-bar
if errorlevel 1 goto :download_failed

if defined ZIP_SHA (
    echo.
    echo [INFO] Verificando SHA-256...
    set "ACTUAL_SHA="
    for /f "usebackq tokens=*" %%h in (`powershell -NoProfile -Command "(Get-FileHash -Algorithm SHA256 '%ZIP_PATH%').Hash.ToLower()"`) do set "ACTUAL_SHA=%%h"
    if /i not "!ACTUAL_SHA!"=="%ZIP_SHA%" (
        echo [ERROR] El SHA-256 del zip no coincide con el de la release.
        echo         Esperado: %ZIP_SHA%
        echo         Recibido: !ACTUAL_SHA!
        call :maybe_pause
        exit /b 1
    )
    echo        SHA-256 correcto.
) else (
    echo [WARN] La release no publica digest SHA-256. Se omite la verificacion.
)

echo.
echo [INFO] Extrayendo release...
mkdir "%EXTRACT_DIR%" >nul 2>&1
powershell -NoProfile -Command "Expand-Archive -Path '%ZIP_PATH%' -DestinationPath '%EXTRACT_DIR%' -Force"
if errorlevel 1 goto :extract_failed

rem La raiz del bundle dentro del zip se localiza via engine\BUILD.json.
set "BUNDLE_ROOT="
for /f "delims=" %%f in ('dir /b /s "%EXTRACT_DIR%\BUILD.json" 2^>nul') do if not defined BUNDLE_ROOT set "BUNDLE_ROOT=%%~dpf"
if defined BUNDLE_ROOT set "BUNDLE_ROOT=!BUNDLE_ROOT:~0,-7!"
rem Quitar el backslash final: "ruta\" en robocopy escapa la comilla y manglea
rem el argumento (el mismo problema que ya se vio en actualizar-llama-cpp.bat).
if defined BUNDLE_ROOT if "!BUNDLE_ROOT:~-1!"=="\" set "BUNDLE_ROOT=!BUNDLE_ROOT:~0,-1!"
if not defined BUNDLE_ROOT (
    echo [ERROR] No se encontro engine\BUILD.json dentro del zip extraido.
    goto :restore_auto_if_needed
)
if not exist "!BUNDLE_ROOT!\engine\strata.exe" (
    echo [ERROR] El bundle extraido no contiene engine\strata.exe.
    goto :restore_auto_if_needed
)

call :backup_current || exit /b 1

echo.
rem Proteccion de la config local (2026-10-15): config\ y start-cocobot.cmd se excluyen
rem del despliegue y ademas se guardan y reponen tal cual, pase lo que pase.
set "CFG_SAFE=%DOWNLOAD_DIR%\config-safe"
robocopy "%STRATA_DIR%\config" "%CFG_SAFE%\config" /E /NFL /NDL /NJH /NJS /NP >nul
copy /y "%STRATA_DIR%\start-cocobot.cmd" "%CFG_SAFE%\" >nul 2>&1
echo [INFO] Desplegando sobre %STRATA_DIR%...
robocopy "!BUNDLE_ROOT!" "%STRATA_DIR%" /E /XD config /XF start-cocobot.cmd /NFL /NDL /NJH /NJS /NP >nul
if %errorlevel% GEQ 8 (
    echo [ERROR] Fallo al copiar archivos nuevos.
    goto :restore_auto_if_needed
)
robocopy "%CFG_SAFE%\config" "%STRATA_DIR%\config" /E /IS /IT /NFL /NDL /NJH /NJS /NP >nul
copy /y "%CFG_SAFE%\start-cocobot.cmd" "%STRATA_DIR%\" >nul 2>&1
call :check_config

rem Reaplicar el parche local de tools\nvfp4_convert.py: anade
rem --use-temp-file al argv de convert_hf_to_gguf (evita llenar el
rem disco en la conversion NVFP4). El zip lo trae sin el parche.
powershell -NoProfile -Command "$p='%STRATA_DIR%\tools\nvfp4_convert.py'; if (Test-Path $p) { $c=[IO.File]::ReadAllText($p); if (-not $c.Contains('--use-temp-file')) { $n=$c.Replace('\"--outfile\", str(out)]','\"--outfile\", str(out), \"--use-temp-file\"]'); if ($n -ne $c) { [IO.File]::WriteAllText($p,$n); Write-Host '        Parche local (--use-temp-file) reaplicado en tools\nvfp4_convert.py.' } else { Write-Host '        [WARN] Patron del parche no encontrado en nvfp4_convert.py. Reaplicalo a mano.' } } else { Write-Host '        Parche local (--use-temp-file) ya presente.' } } else { Write-Host '        [WARN] No existe tools\nvfp4_convert.py.' }"

rem Dependencias del servidor por si la nueva release las cambia.
if exist "%STRATA_DIR%\.venv-serve\Scripts\python.exe" (
    echo.
    echo [INFO] Actualizando dependencias de serve ^(.venv-serve^)...
    "%STRATA_DIR%\.venv-serve\Scripts\python.exe" -m pip install -q -r "%STRATA_DIR%\requirements-serve.txt"
    if errorlevel 1 echo [WARN] pip fallo. Revisa .venv-serve a mano si el servidor no arranca.
)

call :verify_install || goto :restore_auto_if_needed
rd /s /q "%DOWNLOAD_DIR%" >nul 2>&1
goto :success


:download_failed
echo [ERROR] Fallo la descarga de la release.
call :maybe_pause
exit /b 1

:extract_failed
echo [ERROR] Fallo la extraccion de la release.
call :maybe_pause
exit /b 1


:backup_current
echo.
echo [INFO] Deteniendo Strata si esta en ejecucion...
taskkill /f /im strata.exe >nul 2>&1
if %errorlevel%==0 (
    echo        strata.exe detenido.
) else (
    echo        strata.exe no estaba en ejecucion.
)
taskkill /f /im strata-vision.exe >nul 2>&1
rem Solo el python del servidor Strata (serve.server), no cualquier python.
powershell -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | Where-Object { $_.CommandLine -match 'serve\.server' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host ('        Servidor Strata (PID ' + $_.ProcessId + ') detenido.') }"
timeout /t 2 /nobreak >nul

for /f "tokens=*" %%d in ('powershell -NoProfile -Command "Get-Date -Format yyyy-MM-dd_HH-mm"') do set "FECHA=%%d"
set "BACKUP_DIR=%BACKUP_BASE%\strata-nvfp4-backup-%FECHA%"

echo [INFO] Creando backup en: %BACKUP_DIR%
echo        ^(excluye pack\, mtp-orca\, models\, .venv-serve\ y strata.log^)
robocopy "%STRATA_DIR%" "%BACKUP_DIR%" /E /XD pack mtp-orca models .venv-serve /XF strata.log /NFL /NDL /NJH /NJS /NP >nul
if %errorlevel% GEQ 8 (
    echo [ERROR] Fallo al crear backup. Abortando.
    call :maybe_pause
    exit /b 1
)
echo        Backup creado correctamente.
exit /b 0


:verify_install
echo.
echo [INFO] Verificando instalacion...
if not exist "%STRATA_DIR%\engine\strata.exe" (
    echo [ERROR] engine\strata.exe no existe tras instalar.
    exit /b 1
)
if not exist "%STRATA_DIR%\serve\server.py" (
    echo [ERROR] serve\server.py no existe tras instalar.
    exit /b 1
)
set "NEW_VER="
for /f "usebackq tokens=*" %%v in (`powershell -NoProfile -Command "try { (Get-Content '%STRATA_DIR%\engine\BUILD.json' -Raw | ConvertFrom-Json).version } catch { exit 1 }"`) do set "NEW_VER=%%v"
if not defined NEW_VER (
    echo [ERROR] No se pudo leer la version en engine\BUILD.json.
    exit /b 1
)
echo        Version instalada: %NEW_VER%
if defined LATEST_TAG if /i not "%NEW_VER%"=="%TAG_NOV%" (
    echo [WARN] BUILD.json dice %NEW_VER% y se esperaba %TAG_NOV%. Revisa el changelog.
)
rem Comprobacion de que el binario arranca (sin argumentos imprime ayuda).
pushd "%STRATA_DIR%\engine" >nul
strata.exe > "%TEMP%\strata-ver.txt" 2>&1
popd >nul
findstr /i /c:"--pack" "%TEMP%\strata-ver.txt" >nul 2>&1
if errorlevel 1 (
    echo [ERROR] strata.exe no responde como se espera.
    del "%TEMP%\strata-ver.txt" >nul 2>&1
    exit /b 1
)
del "%TEMP%\strata-ver.txt" >nul 2>&1
echo        strata.exe operativo.
exit /b 0


:restore_menu
echo.
echo [INFO] Backups disponibles:
echo.
set "COUNT=0"
for /f "tokens=*" %%d in ('dir /b /ad /o-n "%BACKUP_BASE%\strata-nvfp4-backup-*" 2^>nul') do (
    set /a COUNT+=1
    set "BK_!COUNT!=%%d"
    echo   [!COUNT!] %%d
)

if %COUNT%==0 (
    echo [ERROR] No se encontraron backups.
    call :maybe_pause
    exit /b 1
)

echo.
set /p "BK_CHOICE=Elige el backup a restaurar: "
set "CHOSEN_BK=!BK_%BK_CHOICE%!"
if not defined CHOSEN_BK (
    echo [ERROR] Opcion no valida.
    call :maybe_pause
    exit /b 1
)

set "BACKUP_DIR=%BACKUP_BASE%\%CHOSEN_BK%"
call :restore_from_backup
call :maybe_pause
exit /b %errorlevel%


:restore_auto_if_needed
echo.
echo [ERROR] La actualizacion no se completo correctamente.
if defined BACKUP_DIR (
    echo [INFO] Restaurando automaticamente desde: %BACKUP_DIR%
    call :restore_from_backup
) else (
    echo [WARN] No hay backup definido para restauracion automatica.
)
rd /s /q "%DOWNLOAD_DIR%" >nul 2>&1
call :maybe_pause
exit /b 1


:restore_from_backup
if not exist "%BACKUP_DIR%\engine\strata.exe" (
    echo [ERROR] Backup invalido: %BACKUP_DIR%
    exit /b 1
)
taskkill /f /im strata.exe >nul 2>&1
taskkill /f /im strata-vision.exe >nul 2>&1
powershell -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name='python.exe'\" | Where-Object { $_.CommandLine -match 'serve\.server' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }" >nul 2>&1
timeout /t 2 /nobreak >nul
rem config\ y start-cocobot.cmd NO se restauran: un backup antiguo pisaria la config
rem buena (paso el 2026-10-15). Si hace falta, copialos a mano desde el backup.
robocopy "%BACKUP_DIR%" "%STRATA_DIR%" /E /XD config /XF start-cocobot.cmd /NFL /NDL /NJH /NJS /NP >nul
if %errorlevel% GEQ 8 (
    echo [ERROR] Fallo la restauracion.
    exit /b 1
)
echo [INFO] Restauracion completada ^(config\ y start-cocobot.cmd se conservan^).
call :check_config
call :print_current_version
exit /b 0


:check_config
rem Avisa si cocobot.json ha perdido los ajustes clave (cache de conversaciones en disco).
findstr /c:"--conversation-disk-persist" "%STRATA_DIR%\config\cocobot.json" >nul 2>&1
if errorlevel 1 (
    echo.
    echo [WARN] config\cocobot.json NO tiene --conversation-disk-persist.
    echo        Copia buena de referencia: config\cocobot.json.golden
) else (
    echo        config\cocobot.json conservado ^(cache de conversaciones en disco OK^).
)
exit /b 0


:fetch_latest
rem Una sola llamada a la API: tag | nombre del asset | digest sha256.
set "LATEST_TAG="
set "ZIP_NAME="
set "ZIP_SHA="
set "TAG_NOV="
for /f "usebackq tokens=1,2,3 delims=|" %%t in (`powershell -NoProfile -Command "try { $r = Invoke-RestMethod -Headers @{ 'User-Agent'='OpenclawUpdater' } -Uri '%RELEASE_API%'; $a = $r.assets | Where-Object { $_.name -match '^strata-nvfp4-.*-windows-x64\.zip$' } | Select-Object -First 1; if (-not $a) { exit 1 }; ($r.tag_name + '|' + $a.name + '|' + $a.digest) } catch { exit 1 }"`) do ( set "LATEST_TAG=%%t" & set "ZIP_NAME=%%u" & set "ZIP_SHA=%%v" )
if "%ZIP_SHA:~0,7%"=="sha256:" set "ZIP_SHA=%ZIP_SHA:~7%"
if defined LATEST_TAG set "TAG_NOV=%LATEST_TAG:~1%"
exit /b 0


:print_current_version
echo [INFO] Version instalada actualmente:
set "CUR_VER="
for /f "usebackq tokens=*" %%v in (`powershell -NoProfile -Command "try { (Get-Content '%STRATA_DIR%\engine\BUILD.json' -Raw | ConvertFrom-Json).version } catch { exit 1 }"`) do set "CUR_VER=%%v"
if defined CUR_VER (echo        %CUR_VER%) else (echo        [desconocida - no se pudo leer engine\BUILD.json])
exit /b 0


:success
echo.
echo ============================================================
echo          ACTUALIZACION COMPLETADA CON EXITO
echo ============================================================
if defined BACKUP_DIR echo Backup guardado en: %BACKUP_DIR%
echo.
echo Recuerda relanzar Strata ^(start-cocobot.cmd o start-hermes.ps1^)
echo para que la nueva build haga efecto.
echo.
call :maybe_pause
exit /b 0


:maybe_pause
rem La pausa final la hace siempre el proceso externo.
exit /b 0
