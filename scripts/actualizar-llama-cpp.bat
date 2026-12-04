@echo off
chcp 65001 >nul
setlocal EnableExtensions EnableDelayedExpansion

rem ============================================================
rem Actualizador de llama.cpp para Openclaw/Hermes (Windows CUDA)
rem - Opcion 1: instala la ultima release oficial de GitHub.
rem - Opcion 2: compila master desde codigo fuente. Usar cuando
rem   necesitamos commits que aun no estan en releases/latest.
rem ============================================================

set "LLAMA_DIR=E:\Workspace\Openclaw\llama-cpp"
set "BACKUP_BASE=E:\Workspace\Openclaw"
set "SRC_DIR=E:\Workspace\Openclaw\llama.cpp-src"
set "BUILD_DIR=%SRC_DIR%\build-cuda"
set "DOWNLOAD_DIR=%TEMP%\llama-update"
set "RELEASE_API=https://api.github.com/repos/ggml-org/llama.cpp/releases/latest"
set "REPO_URL=https://github.com/ggml-org/llama.cpp.git"

echo.
echo ============================================================
echo          ACTUALIZADOR DE LLAMA.CPP (CUDA 13.1)
echo ============================================================
echo.

if not exist "%LLAMA_DIR%" (
    echo [ERROR] No se encuentra la carpeta: %LLAMA_DIR%
    call :maybe_pause
    exit /b 1
)

call :print_current_version
echo.
echo [1] Instalar ultima release oficial publicada
echo [2] Compilar e instalar master desde codigo fuente
echo [3] Restaurar desde backup
echo [4] Salir
echo.
if defined HERMES_UPDATER_CHOICE (
    set "OPCION=%HERMES_UPDATER_CHOICE%"
    echo Elige una opcion ^(1/2/3/4^): %OPCION%
) else (
    set /p "OPCION=Elige una opcion (1/2/3/4): "
)

if "%OPCION%"=="1" goto :update_release
if "%OPCION%"=="2" goto :update_master
if "%OPCION%"=="3" goto :restore_menu
if "%OPCION%"=="4" exit /b 0

echo [ERROR] Opcion no valida.
call :maybe_pause
exit /b 1


:update_release
echo.
echo [INFO] Consultando ultima release oficial...
if exist "%DOWNLOAD_DIR%" rd /s /q "%DOWNLOAD_DIR%" >nul 2>&1
mkdir "%DOWNLOAD_DIR%" >nul 2>&1

for /f "usebackq tokens=*" %%t in (`powershell -NoProfile -Command "try { (Invoke-RestMethod -Headers @{ 'User-Agent'='OpenclawUpdater' } -Uri '%RELEASE_API%').tag_name } catch { exit 1 }"`) do set "LATEST_TAG=%%t"

if not defined LATEST_TAG (
    echo [ERROR] No se pudo obtener la ultima release desde GitHub.
    call :maybe_pause
    exit /b 1
)

echo        Release: %LATEST_TAG%

rem Detecta dinamicamente el asset CUDA 13.x mas alto (los nombres cambian de release
rem en release: antes era win-cuda-13.1, ahora 13.3, etc.). Evita el 404 por hardcodear.
set "LLAMA_ZIP="
for /f "usebackq tokens=*" %%a in (`powershell -NoProfile -Command "try { ((Invoke-RestMethod -Headers @{ 'User-Agent'='OpenclawUpdater' } -Uri '%RELEASE_API%').assets | Where-Object { $_.name -match '^llama-.*-bin-win-cuda-13\..*-x64\.zip$' } | Sort-Object name -Descending | Select-Object -First 1).name } catch { exit 1 }"`) do set "LLAMA_ZIP=%%a"
for /f "usebackq tokens=*" %%a in (`powershell -NoProfile -Command "try { ((Invoke-RestMethod -Headers @{ 'User-Agent'='OpenclawUpdater' } -Uri '%RELEASE_API%').assets | Where-Object { $_.name -match '^cudart-llama-bin-win-cuda-13\..*-x64\.zip$' } | Sort-Object name -Descending | Select-Object -First 1).name } catch { exit 1 }"`) do set "CUDART_ZIP=%%a"

if not defined LLAMA_ZIP (
    echo [ERROR] No se encontro ningun asset win-cuda-13.x en la release %LATEST_TAG%.
    call :maybe_pause
    exit /b 1
)
echo        Asset:   %LLAMA_ZIP%

set "LLAMA_URL=https://github.com/ggml-org/llama.cpp/releases/download/%LATEST_TAG%/%LLAMA_ZIP%"
set "CUDART_URL=https://github.com/ggml-org/llama.cpp/releases/download/%LATEST_TAG%/%CUDART_ZIP%"
set "LLAMA_ZIP_PATH=%DOWNLOAD_DIR%\%LLAMA_ZIP%"
set "CUDART_ZIP_PATH=%DOWNLOAD_DIR%\%CUDART_ZIP%"
set "EXTRACT_DIR=%DOWNLOAD_DIR%\extracted"

echo.
echo [INFO] Descargando binarios llama.cpp...
curl.exe --fail -L -o "%LLAMA_ZIP_PATH%" "%LLAMA_URL%" --progress-bar
if errorlevel 1 goto :download_failed

echo.
echo [INFO] Descargando runtime CUDA incluido en la release...
curl.exe --fail -L -o "%CUDART_ZIP_PATH%" "%CUDART_URL%" --progress-bar
if errorlevel 1 (
    echo [WARN] No se pudo descargar %CUDART_ZIP%. Se continuara con los DLL existentes si aplica.
)

mkdir "%EXTRACT_DIR%" >nul 2>&1
echo.
echo [INFO] Extrayendo release...
powershell -NoProfile -Command "Expand-Archive -Path '%LLAMA_ZIP_PATH%' -DestinationPath '%EXTRACT_DIR%' -Force"
if errorlevel 1 goto :extract_failed
if exist "%CUDART_ZIP_PATH%" powershell -NoProfile -Command "Expand-Archive -Path '%CUDART_ZIP_PATH%' -DestinationPath '%EXTRACT_DIR%' -Force"

set "INSTALL_SRC="
for /f "delims=" %%f in ('dir /b /s "%EXTRACT_DIR%\llama-server.exe" 2^>nul') do if not defined INSTALL_SRC set "INSTALL_SRC=%%~dpf"
if not defined INSTALL_SRC (
    echo [ERROR] No se encontro llama-server.exe dentro de la release extraida.
    goto :restore_auto_if_needed
)

call :backup_current || exit /b 1
call :install_from_dir "%INSTALL_SRC%" || goto :restore_auto_if_needed

rem Copia DLLs auxiliares de cudart aunque esten en otra subcarpeta del zip.
for /f "delims=" %%f in ('dir /b /s "%EXTRACT_DIR%\*.dll" 2^>nul') do copy /y "%%f" "%LLAMA_DIR%\" >nul 2>&1

call :verify_install || goto :restore_auto_if_needed
rd /s /q "%DOWNLOAD_DIR%" >nul 2>&1
goto :success


:update_master
echo.
echo [INFO] Preparando compilacion de master desde codigo fuente...
call :check_build_tools || exit /b 1
call :find_vcvars || exit /b 1

if not exist "%SRC_DIR%\.git" (
    echo [INFO] Clonando llama.cpp en %SRC_DIR%...
    git clone "%REPO_URL%" "%SRC_DIR%"
    if errorlevel 1 (
        echo [ERROR] Fallo al clonar llama.cpp.
        call :maybe_pause
        exit /b 1
    )
) else (
    echo [INFO] Actualizando repositorio local...
    pushd "%SRC_DIR%" >nul
    git fetch origin
    if errorlevel 1 ( popd >nul & echo [ERROR] git fetch fallo. & call :maybe_pause & exit /b 1 )
    git checkout master
    if errorlevel 1 ( popd >nul & echo [ERROR] git checkout master fallo. & call :maybe_pause & exit /b 1 )
    git diff --quiet -- tools/ui/package-lock.json
    if errorlevel 1 (
        echo [INFO] Descartando cambios generados en tools/ui/package-lock.json...
        git restore --worktree -- tools/ui/package-lock.json
        if errorlevel 1 ( popd >nul & echo [ERROR] No se pudo limpiar tools/ui/package-lock.json. & call :maybe_pause & exit /b 1 )
    )
    git pull --ff-only origin master
    if errorlevel 1 ( popd >nul & echo [ERROR] git pull --ff-only fallo. Revisa cambios locales en %SRC_DIR%. & call :maybe_pause & exit /b 1 )
    popd >nul
)

pushd "%SRC_DIR%" >nul
for /f "tokens=*" %%c in ('git rev-parse --short HEAD') do set "SOURCE_COMMIT=%%c"
popd >nul
echo        Commit master: %SOURCE_COMMIT%

echo.
echo [INFO] Configurando entorno Visual Studio...
call "%VCVARS%" >nul
if errorlevel 1 (
    echo [ERROR] No se pudo cargar vcvars64.bat.
    call :maybe_pause
    exit /b 1
)

echo.
echo [INFO] Configurando CMake + Ninja + CUDA...
if exist "%BUILD_DIR%\CMakeCache.txt" if not exist "%BUILD_DIR%\build.ninja" (
    echo [WARN] Build anterior incompleto detectado. Limpiando %BUILD_DIR%...
    rd /s /q "%BUILD_DIR%"
)
cmake -S "%SRC_DIR%" -B "%BUILD_DIR%" -G Ninja -DCMAKE_BUILD_TYPE=Release -DGGML_CUDA=ON -DGGML_CUDA_FA_ALL_QUANTS=ON -DGGML_NATIVE=ON -DCMAKE_CUDA_ARCHITECTURES=120 -DCMAKE_CUDA_FLAGS="-allow-unsupported-compiler" -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF
if errorlevel 1 (
    echo [ERROR] CMake configure fallo.
    call :maybe_pause
    exit /b 1
)

echo.
echo [INFO] Compilando llama-server...
cmake --build "%BUILD_DIR%" --config Release --target llama-server -j %NUMBER_OF_PROCESSORS%
if errorlevel 1 (
    echo [ERROR] La compilacion fallo.
    call :maybe_pause
    exit /b 1
)

set "BUILD_BIN=%BUILD_DIR%\bin"
if not exist "%BUILD_BIN%\llama-server.exe" (
    set "BUILD_BIN="
    for /f "delims=" %%f in ('dir /b /s "%BUILD_DIR%\llama-server.exe" 2^>nul') do if not defined BUILD_BIN set "BUILD_BIN=%%~dpf"
)
if not defined BUILD_BIN (
    echo [ERROR] No se encontro llama-server.exe tras compilar.
    call :maybe_pause
    exit /b 1
)

call :backup_current || exit /b 1
call :install_from_dir "%BUILD_BIN%" || goto :restore_auto_if_needed
call :verify_install || goto :restore_auto_if_needed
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
echo [INFO] Deteniendo llama-server si esta en ejecucion...
taskkill /f /im llama-server.exe >nul 2>&1
if %errorlevel%==0 (
    echo        llama-server detenido.
    timeout /t 2 /nobreak >nul
) else (
    echo        llama-server no estaba en ejecucion.
)

for /f "tokens=*" %%d in ('powershell -NoProfile -Command "Get-Date -Format yyyy-MM-dd_HH-mm"') do set "FECHA=%%d"
set "BACKUP_DIR=%BACKUP_BASE%\llama-cpp-backup-%FECHA%"

echo [INFO] Creando backup en: %BACKUP_DIR%
robocopy "%LLAMA_DIR%" "%BACKUP_DIR%" /E /NFL /NDL /NJH /NJS /NP >nul
if %errorlevel% GEQ 8 (
    echo [ERROR] Fallo al crear backup. Abortando.
    call :maybe_pause
    exit /b 1
)
echo        Backup creado correctamente.
exit /b 0


:install_from_dir
set "SRC=%~1"
rem Quita el backslash final: una ruta tipo "C:\...\extracted\" rompe robocopy porque
rem el \" final escapa la comilla de cierre y mangla el argumento (errorlevel >= 8).
if defined SRC if "%SRC:~-1%"=="\" set "SRC=%SRC:~0,-1%"
if not exist "%SRC%\llama-server.exe" (
    echo [ERROR] La fuente de instalacion no contiene llama-server.exe: %SRC%
    exit /b 1
)
echo.
echo [INFO] Instalando desde: %SRC%
del /q "%LLAMA_DIR%\*.exe" >nul 2>&1
del /q "%LLAMA_DIR%\*.dll" >nul 2>&1
robocopy "%SRC%" "%LLAMA_DIR%" /E /NFL /NDL /NJH /NJS /NP >nul
if %errorlevel% GEQ 8 (
    echo [ERROR] Fallo al copiar archivos nuevos.
    exit /b 1
)
rem El "del *.exe" de antes elimina los binarios de video del wrapper
rem (ffmpeg.exe/ffprobe.exe = wrapper anti-deadlock #24429, y *_real.exe
rem = BtbN originales). Se restauran del backup que acaba de crearse.
rem Salida visible + reintento (2s) + verificacion dura: si un wrapper que
rem estaba en el backup no llego a la instalacion, el label termina con
rem exit /b 1 y el llamador dispara :restore_auto_if_needed. Asi el fallo
rem ya no se cierra en silencio como "COMPLETADA CON EXITO".
if defined BACKUP_DIR (
    set "WRAPPER_FAIL=0"
    for %%f in (ffmpeg.exe ffmpeg_real.exe ffprobe.exe ffprobe_real.exe) do (
        if exist "!BACKUP_DIR!\%%f" (
            echo        Restaurando %%f...
            copy /y "!BACKUP_DIR!\%%f" "%LLAMA_DIR%\%%f"
            if !errorlevel! NEQ 0 (
                echo        [WARN] Fallo primera copia de %%f. Reintentando en 2s...
                timeout /t 2 /nobreak >nul
                copy /y "!BACKUP_DIR!\%%f" "%LLAMA_DIR%\%%f"
            )
            if not exist "%LLAMA_DIR%\%%f" (
                echo [ERROR] WRAPPER PERDIDO: %%f falta en la instalacion y estaba en el backup.
                set "WRAPPER_FAIL=1"
            )
        )
    )
    if "!WRAPPER_FAIL!"=="0" (
        echo        Wrapper de video ^(ffmpeg/ffprobe^) restaurado del backup.
    )
)
if defined WRAPPER_FAIL if "!WRAPPER_FAIL!"=="1" (
    echo [ERROR] El wrapper de video no se restablecio por completo. Abortando instalacion para restaurar.
    exit /b 1
)
exit /b 0


:verify_install
echo.
echo [INFO] Verificando instalacion...
if not exist "%LLAMA_DIR%\llama-server.exe" (
    echo [ERROR] llama-server.exe no existe tras instalar.
    exit /b 1
)
pushd "%LLAMA_DIR%" >nul
llama-server.exe --version > "%TEMP%\llama-ver.txt" 2>&1
set "VERIFY_EXIT=%errorlevel%"
popd >nul
type "%TEMP%\llama-ver.txt"
del "%TEMP%\llama-ver.txt" >nul 2>&1
if not "%VERIFY_EXIT%"=="0" (
    echo [ERROR] llama-server.exe --version fallo.
    exit /b 1
)
exit /b 0


:restore_menu
echo.
echo [INFO] Backups disponibles:
echo.
set "COUNT=0"
for /f "tokens=*" %%d in ('dir /b /ad /o-n "%BACKUP_BASE%\llama-cpp-backup-*" 2^>nul') do (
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
if not exist "%BACKUP_DIR%\llama-server.exe" (
    echo [ERROR] Backup invalido: %BACKUP_DIR%
    exit /b 1
)
taskkill /f /im llama-server.exe >nul 2>&1
timeout /t 2 /nobreak >nul
del /q "%LLAMA_DIR%\*.exe" >nul 2>&1
del /q "%LLAMA_DIR%\*.dll" >nul 2>&1
robocopy "%BACKUP_DIR%" "%LLAMA_DIR%" /E /NFL /NDL /NJH /NJS /NP >nul
if %errorlevel% GEQ 8 (
    echo [ERROR] Fallo la restauracion.
    exit /b 1
)
echo [INFO] Restauracion completada.
call :print_current_version
exit /b 0


:check_build_tools
where git >nul 2>&1 || (echo [ERROR] git no esta en PATH. & call :maybe_pause & exit /b 1)
where cmake >nul 2>&1 || (echo [ERROR] cmake no esta en PATH. & call :maybe_pause & exit /b 1)
where ninja >nul 2>&1 || (echo [ERROR] ninja no esta en PATH. & call :maybe_pause & exit /b 1)
where nvcc >nul 2>&1 || (echo [ERROR] nvcc no esta en PATH. Instala/activa CUDA Toolkit 13.1. & call :maybe_pause & exit /b 1)
exit /b 0


:find_vcvars
set "VCVARS="
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if exist "%VSWHERE%" (
    for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSROOT=%%i"
    if defined VSROOT if exist "!VSROOT!\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=!VSROOT!\VC\Auxiliary\Build\vcvars64.bat"
)
if not defined VCVARS (
    for /f "delims=" %%f in ('dir /b /s "%ProgramFiles(x86)%\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat" 2^>nul') do if not defined VCVARS set "VCVARS=%%f"
)
if not defined VCVARS (
    echo [ERROR] No se encontro vcvars64.bat. Instala Visual Studio Build Tools con C++.
    call :maybe_pause
    exit /b 1
)
echo        vcvars64: %VCVARS%
exit /b 0


:print_current_version
echo [INFO] Version instalada actualmente:
pushd "%LLAMA_DIR%" >nul 2>&1
llama-server.exe --version > "%TEMP%\llama-ver.txt" 2>&1
popd >nul 2>&1
findstr /i "^version" "%TEMP%\llama-ver.txt" 2>nul
if errorlevel 1 type "%TEMP%\llama-ver.txt"
del "%TEMP%\llama-ver.txt" >nul 2>&1
exit /b 0


:success
echo.
echo ============================================================
echo          ACTUALIZACION COMPLETADA CON EXITO
echo ============================================================
if defined BACKUP_DIR echo Backup guardado en: %BACKUP_DIR%
if defined SOURCE_COMMIT echo Commit compilado: %SOURCE_COMMIT%
echo.
call :maybe_pause
exit /b 0


:maybe_pause
if not defined HERMES_UPDATER_NO_PAUSE pause
exit /b 0
