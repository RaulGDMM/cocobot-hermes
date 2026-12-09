# Hermes Agent Startup Script
# Uso:
#   .\start-hermes.ps1            -> arranca todo (llama-server + gateway + broker + ...)
#   .\start-hermes.ps1 -LlamaOnly -> SOLO llama-server con el perfil seleccionado
#   .\start-hermes.ps1 -Model qwen38_27b_unsloth_q6k_mtp -> usa ese modelo en este arranque (no modifica el default)
param([switch]$LlamaOnly, [string]$Model, [ValidateSet('normal','uncensored','basalt','basalt-mxfp8','basalt-uncensored','basalt-mxfp8-uncensored','qwen4')][string]$StrataProfile)
#   .\start-hermes.ps1 -StrataProfile uncensored -> fija y persiste el perfil de Strata (normal = sin control vector, por defecto)

# ---- CONFIGURACION ----
# Instalacion de llama.cpp: "stable" (mainline), "latest" (pruebas), "ik_llama" (fork con KV Q6_0 y MTP), "beellama" (DFlash + TurboQuant)
# ik_llama: KV Q6_0 (Hadamard rotations) para mas ctx, pero NO tiene --kv-unified asi que
# cada slot queda limitado a ctx/parallel tokens (vs mainline donde un slot puede usar todo el ctx).
# MTP tampoco funciona con multimodal. Volver a ik_llama cuando ambos problemas esten resueltos.
$useLlamaInstall = "stable"

# Modelo LLM: "qwen38_27b_unsloth_q6k_mtp", "qwen38_27b_unsloth_q6k_dflash2", "qwen38_27b_nvfp4_q8attn_mtp", "gemma4", "qwen38_flashnext_nvfp4", "ignis_27b_nvfp4"
# 2026-08-31: DFlash2 queda como perfil experimental tras el A/B; no usar como
# default hasta que llama.cpp resuelva la corrupción del draft KV con mtmd (#27408).
# 2026-10-04: Strata NVFP4 (Qwen3.8-Flash-Next 125B MoE, OrcaRouter uncensored, NVFP4 4.5-bit,
# MTP integrado, low-RAM mode 64GB RAM, vision, ctx 262K, API en :8097).
# 2026-10-17: el pack orca fue RETIRADO y sustituido por el bundle oficial qwen-nvfp4-gptq
# (+ control vector uncensor); los ficheros de orca se borraron. Rutas en el bloque de abajo.
# 2026-11-13: prueba del engine ignis (Qwen3.8-27B NVFP4+DFlash2) — descartado
# (modelo 27B menos capaz que el 177B y el spec-decode rinde mal en contexto largo).
# 2026-11-13 (final): Strata flash-next en modo NORMAL (el quant normal se nota mas
# inteligente que uncensored para Cocobot).
$useModel = "qwen38_flashnext_nvfp4"
if ($Model) { $useModel = $Model }

# Herramienta browser: $true para activarla, $false para desactivarla
$useBrowserTool = $true

# Open WebUI: $true para arrancar la interfaz web en puerto 8080
$useOpenWebUI = $false

# Hermes WebUI: $true para arrancar hermes-webui en puerto 8787 (WSL)
# 2026-10-10: desactivado (fuera de casa -> Telegram, en casa -> Hermes Desktop).
# Poner $true para volver a activarlo. Libera RAM al arranque para el budget de Strata.
$useHermesWebUI = $false

# Hermes Desktop backend: hermes serve en WSL, consumido por la app nativa Windows
$hermesDesktopPort = 9119

# Whisper + Wyoming bridges (Home Assistant): $true para arrancar whisper-server y bridges STT/TTS
# Discord y Telegram usan el STT interno de Hermes, no necesitan esto.
$useWhisper = $false
# -----------------------

# Auto-relaunch inside Windows Terminal so all services open as tabs
if (-not $env:WT_SESSION) {
    $wtExe = Get-Command wt.exe -ErrorAction SilentlyContinue
    if ($wtExe) {
        $scriptPath = $MyInvocation.MyCommand.Path
        $relaunchTitle = if ($LlamaOnly) { "Solo llama-server" } else { "Hermes Startup" }
        $extraArgs = @()
        if ($LlamaOnly) { $extraArgs = @("-LlamaOnly") }
        if ($Model) { $extraArgs += @("-Model", $Model) }
        wt.exe new-tab --title $relaunchTitle -- powershell.exe -ExecutionPolicy Bypass -NoExit -File $scriptPath @extraArgs
        exit
    }
}

# Paths: scripts in local scripts/ folder, binaries & models in Openclaw/
$scriptsRoot = Join-Path $PSScriptRoot "scripts"
$openclawRoot = Join-Path (Split-Path $PSScriptRoot) "Openclaw"

# Resolver perfil activo de :8097 antes de pintar el banner
$strataCfgDirEarly = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\config"
$strataProfileFileEarly = Join-Path $strataCfgDirEarly "strata-profile.txt"
if ($StrataProfile -and (Test-Path $strataCfgDirEarly)) {
    $profileComments = @(Get-Content $strataProfileFileEarly -ErrorAction SilentlyContinue | Select-Object -Skip 1)
    Set-Content -Path $strataProfileFileEarly -Value (@($StrataProfile) + $profileComments) -Encoding ASCII
}
$activeStrataProfile = if (Test-Path $strataProfileFileEarly) { "$(Get-Content $strataProfileFileEarly -TotalCount 1)".Trim() } else { "normal" }
if (-not $activeStrataProfile) { $activeStrataProfile = "normal" }

Write-Host "========================================" -ForegroundColor Magenta
$bannerTitle = if ($LlamaOnly) { "  Solo llama-server" } else { "  Hermes Agent Startup Script" }
Write-Host $bannerTitle -ForegroundColor Magenta
Write-Host "========================================" -ForegroundColor Magenta
if ($useModel -eq "qwen38_flashnext_nvfp4" -and $activeStrataProfile -in @("qwen4","basalt","basalt-mxfp8","basalt-uncensored","basalt-mxfp8-uncensored")) {
    Write-Host "  Modelo: qwen4-35b (perfil :8097 = $activeStrataProfile)" -ForegroundColor Gray
} else {
    Write-Host "  Modelo: $useModel" -ForegroundColor Gray
}
Write-Host "  llama.cpp: $useLlamaInstall" -ForegroundColor Gray
Write-Host "  Browser tool: $useBrowserTool" -ForegroundColor Gray
Write-Host "  Open WebUI: $useOpenWebUI" -ForegroundColor Gray
Write-Host "  Hermes WebUI: $useHermesWebUI" -ForegroundColor Gray
Write-Host ""

# Helper: find a script locally first, then fall back to Openclaw
function Find-Script {
    param([string]$Name)
    $local = Join-Path $scriptsRoot $Name
    if (Test-Path $local) { return $local }
    $fallback = Join-Path $openclawRoot $Name
    if (Test-Path $fallback) { return $fallback }
    return $null
}

$brokerPort = 8791
$brokerProcess = $null
$llamaNeedsWarmup = $false
$wyomingSttPid = $null
$wyomingTtsPid = $null

$useWTTabs = $null -ne $env:WT_SESSION
if ($useWTTabs) {
    Write-Host "  Windows Terminal: los servicios se abriran en pestanas" -ForegroundColor DarkCyan
} else {
    Write-Host "  Terminal clasica: los servicios se abriran en ventanas separadas" -ForegroundColor DarkCyan
}
Write-Host ""

# --- Helper: warm-up ---

function Invoke-LlamaWarmup {
    param([int]$Port = 30000)
    Write-Host "  Forzando carga del modelo en VRAM (warm-up)..." -ForegroundColor Gray
    try {
        $models = Invoke-RestMethod -Uri "http://localhost:${Port}/v1/models" -Method Get -TimeoutSec 10
        $modelId = ($models.data | Where-Object { $_.id -ne "default" -and $_.id -notmatch "draft" } | Select-Object -First 1).id
        if (-not $modelId) { $modelId = ($models.data | Where-Object { $_.id -ne "default" } | Select-Object -First 1).id }
        if (-not $modelId) { $modelId = $models.data[0].id }
    } catch {
        $modelId = if ($useModel -eq "gemma4") { "gemma4-31b" } else { "qwen3.8-27b" }
    }
    Write-Host "  Modelo: $modelId" -ForegroundColor Gray
    $warmupBody = @{
        model = $modelId
        messages = @(@{ role = "user"; content = "hi" })
        max_tokens = 1
        temperature = 0
        stream = $false
    } | ConvertTo-Json -Depth 3
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $null = Invoke-RestMethod -Uri "http://localhost:${Port}/v1/chat/completions" -Method POST -Body $warmupBody -ContentType "application/json" -TimeoutSec 300
        $sw.Stop()
        Write-Host "  Modelo cargado en VRAM ($([math]::Round($sw.Elapsed.TotalSeconds, 1))s)" -ForegroundColor Gray
    } catch {
        $sw.Stop()
        Write-Host "  Warm-up fallo: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# "loaded" | "dead" (HTTP vivo pero el motor strata.exe murio) | "down"
function Get-StrataState {
    param([int]$Port = 8097)
    try {
        $h = Invoke-RestMethod -Uri "http://localhost:${Port}/health" -Method Get -TimeoutSec 3 -ErrorAction Stop
        if ($h.loaded) { return "loaded" }
        if ($h.status -eq "ok") {
            try {
                $m = Invoke-RestMethod -Uri "http://localhost:${Port}/v1/models" -Method Get -TimeoutSec 3 -ErrorAction Stop
                if ($m.data -and $m.data.Count -gt 0) { return "loaded" }
            } catch {}
        }
        return "dead"
    } catch { return "down" }
}

function Stop-Strata {
    param([int]$Port = 8097)
    Get-CimInstance Win32_Process |
        Where-Object { ($_.CommandLine -like "*serve.server*--engine strata*" -and $_.CommandLine -like "*--port $Port*") -or ($_.Name -in @("python.exe","pythonw.exe") -and $_.CommandLine -like "*serve.server*--engine-bin*basalt.exe*") -or $_.Name -in @("strata.exe", "strata-vision.exe", "basalt.exe", "basalt-vision.exe") -or ($_.Name -eq "llama-server.exe" -and $_.CommandLine -like "*--port $Port*") } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
}

# --- Helper: cerrar Wallpaper Engine antes de lanzar el modelo ---
# 2026-10-29: WE renderiza el fondo en GPU de forma continua y lastima la
# velocidad de Strata. Se cierra con su propio '-close' (taskkill a pelo lo
# relanza: el watchdog lo interpreta como crash).
# 2026-10-29 v2: NO BLOQUEANTE. Se lanza '-close' y un watchdog desacoplado
# remata: si el cierre graceful no termina en 12 s, mata SOLO los PIDs
# capturados al irse (una instancia reabierta a mano a los pocos segundos no
# la toca). El script principal sigue sin esperar nada.
function Stop-WallpaperEngine {
    $weProcs = Get-Process -Name 'wallpaper32','wallpaper64' -ErrorAction SilentlyContinue
    if (-not $weProcs) { return }
    Write-Host "  Cerrando Wallpaper Engine en segundo plano (libera GPU para el modelo)..." -ForegroundColor DarkCyan
    $we = $weProcs | Where-Object { $_.Path } | Select-Object -First 1
    if ($we) {
        try { Start-Process $we.Path -ArgumentList '-close' -WindowStyle Hidden -ErrorAction Stop } catch {}
    }
    # Watchdog en cmd+taskkill (no powershell anidado: Start-Process corrompe
    # los comillas dobles del comando al construir la linea). taskkill mata SOLO
    # los PIDs capturados -> una instancia reabierta a mano no la toca.
    # ping hace de sleep de ~12 s (timeout exige stdin y petaria sin consola).
    $wePidArgs = ($weProcs | ForEach-Object { "/PID " + $_.Id }) -join ' '
    $watchCmd = "ping -n 13 127.0.0.1 -w 1000 >nul & taskkill /F $wePidArgs >nul 2>nul"
    try { Start-Process cmd.exe -ArgumentList '/c', $watchCmd -WindowStyle Hidden } catch {}
}

function Stop-Steam {
    # 2026-11-09: Steam (cliente + steamwebhelpers) acumula 1-1.5 GiB de RAM
    # con el motor corriendo; contribuyo comprobado a los abortos 'RAM low'
    # del guard del 09/11. Se cierra antes de lanzar el modelo para dar ese
    # margen al presupuesto de expertos. taskkill /T se lleva los hijos
    # steamwebhelper. A diferencia de Wallpaper Engine, Steam no se relanza
    # solo al matarlo (vuelve cuando el usuario abre un juego).
    $stProcs = Get-Process -Name 'steam' -ErrorAction SilentlyContinue
    if (-not $stProcs) { return }
    Write-Host "  Cerrando Steam en segundo plano (libera RAM para el modelo)..." -ForegroundColor DarkCyan
    foreach ($sp in $stProcs) {
        try { Start-Process cmd.exe -ArgumentList '/c', "taskkill /F /T /PID $($sp.Id) >nul 2>nul" -WindowStyle Hidden } catch {}
    }
}

function Stop-NvidiaApp {
    # 2026-11-09: la NVIDIA App (GUI + overlay + contenedores de sesion) acumula
    # ~500 MB nada mas abrir sesion. El DLSS Override NO se pierde al cerrarla:
    # vive en el perfil del driver, no en la app. El servicio NvContainerLocalSystem
    # se dejo en MANUAL (09/11) para que los contenedores de sesion no renazcan;
    # NVDisplay.Container (driver) NO se toca. Si hace falta la app (ajustar un
    # DLSS Override), lanzar E:\Workspace\Hermes\nvidia-app.cmd que reactiva el
    # servicio y la abre. Esta funcion cubre el caso de app abierta al relanzar
    # Hermes: mata solo procesos de la sesion de usuario (SessionId -ne 0).
    $userSession = (Get-Process -Id $PID).SessionId
    $nvProcs = Get-Process -Name 'NVIDIA App','NVIDIA Overlay','NVIDIA Backend','NVIDIA Web Helper','nvcontainer','nvtray' -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -ne 0 -and $_.SessionId -eq $userSession }
    if ($nvProcs) {
        Write-Host "  Cerrando NVIDIA App en segundo plano (libera RAM para el modelo)..." -ForegroundColor DarkCyan
        foreach ($np in $nvProcs) {
            try { Start-Process cmd.exe -ArgumentList '/c', "taskkill /F /T /PID $($np.Id) >nul 2>nul" -WindowStyle Hidden } catch {}
        }
    }
    # El servicio NvContainerLocalSystem resucita los contenedores en ~1 s si
    # sigue vivo (y el auto-update de NVIDIA lo re-activaba: hoy tarea
    # self-update deshabilitada + esta tarea). Parar servicios exige admin:
    # se delega en la tarea elevada 'Cocobot NVIDIA Quiet' (sin UAC). Si no
    # existe (equipo nuevo), el taskkill de arriba hace lo que puede.
    if (Get-ScheduledTask -TaskName 'Cocobot NVIDIA Quiet' -ErrorAction SilentlyContinue) {
        try { schtasks /Run /TN 'Cocobot NVIDIA Quiet' 2>$null | Out-Null } catch {}
    }
}

function Stop-Nextcloud {
    # 2026-11-09: el cliente Nextcloud se cierra al arrancar Hermes (sync de
    # Documents en pausa mientras Hermes este arriba; no se auto-relanza, el
    # renace en el siguiente inicio de sesion). taskkill sin miramientos:
    # Nextcloud no tiene watchdog de relanzamiento y la sync se reanuda sola.
    $ncProcs = Get-Process -Name 'nextcloud','nextcloud-crashtool' -ErrorAction SilentlyContinue
    if (-not $ncProcs) { return }
    Write-Host "  Cerrando Nextcloud en segundo plano (sync en pausa hasta el proximo login)..." -ForegroundColor DarkCyan
    foreach ($np in $ncProcs) {
        try { Start-Process cmd.exe -ArgumentList '/c', "taskkill /F /T /PID $($np.Id) >nul 2>nul" -WindowStyle Hidden } catch {}
    }
}

function Stop-FireStorm {
    # 2026-11-09: Zotac FireStorm gestiona el OC de la 5090 (perfil GPU_0_Start_OC:
    # core +240, mem +2500, power 104%) y se autoarranca por la clave WOW6432Node
    # 'FireStormStartUpAutoRun'. El OC queda APLICADO EN EL DRIVER al iniciar sesion
    # y sobrevive al cierre de la app (verificado: power.limit 598W con FireStorm
    # muerto). Cerrarla aqui solo quita la bandeja (59 MB); el OC se mantiene hasta
    # el reinicio. NO quitar su clave de arranque o el proximo boot la grafica ira
    # de serie. AutoOverClock=1 en su cfg.
    $fsProcs = Get-Process -Name 'FireStorm' -ErrorAction SilentlyContinue
    if (-not $fsProcs) { return }
    Write-Host "  Cerrando Zotac FireStorm en segundo plano (el OC queda aplicado en el driver)..." -ForegroundColor DarkCyan
    # FireStorm corre ELEVADO (el OC lo exige): taskkill desde este script sin
    # elevar da Acceso denegado (verificado 09/11). Se delega en la tarea
    # elevada 'Cocobot Stop FireStorm' (sin UAC); el taskkill local se intenta
    # igualmente por si la tarea no existe.
    if (Get-ScheduledTask -TaskName 'Cocobot Stop FireStorm' -ErrorAction SilentlyContinue) {
        try { schtasks /Run /TN 'Cocobot Stop FireStorm' 2>$null | Out-Null } catch {}
    }
    foreach ($fp in $fsProcs) {
        try { Start-Process cmd.exe -ArgumentList '/c', "taskkill /F /T /PID $($fp.Id) >nul 2>nul" -WindowStyle Hidden } catch {}
    }
}

function Stop-AsusSuite {
    # 2026-11-10: a peticion de Raul se cierra tambien la suite ASUS de sesion
    # (Armoury Crate + su infraestructura asus_framework/SocketServer/AcPower/
    # NoiseCanceling/DipAway ~700 MB, SonicStudio 'asusns' y SoundKeeper).
    # Los SERVICIOS (AsusFanControlService, ArmouryCrate.Service, ROGLive...)
    # no se tocan: la ventilacion va por BIOS y son de sesion 0. Renacen en el
    # siguiente login (tareas ASUS de logon intactas) y este script los vuelve
    # a cerrar. Aviso: SoundKeeper mantiene el dispositivo de audio despierto;
    # si el audio del monitor/AVR se cortara durante sesiones de Hermes, es el
    # culpable ausente (reabrir desde Menu Inicio -> Programas -> Inicio).
    $asusProcs = Get-Process -Name 'ArmouryCrate','ArmouryCrate.UserSessionHelper','asus_framework','ArmourySocketServer','ArmourySwAgent','asusns','AcPowerNotification','NoiseCancelingEngine','DipAwayMode','GpuFanHelper','CPUMetricsServer','SoundKeeper64' -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -ne 0 }
    if (-not $asusProcs) {
        # Aun sin procesos, la tarea desactiva el watchdog (ArmouryCrateService +
        # tareas ASUS de Task Scheduler que lo renacen por padre svchost/service).
        if (Get-ScheduledTask -TaskName 'Cocobot ASUS Quiet' -ErrorAction SilentlyContinue) {
            try { schtasks /Run /TN 'Cocobot ASUS Quiet' 2>$null | Out-Null } catch {}
        }
        return
    }
    $mb = [math]::Round(($asusProcs | Measure-Object PrivateMemorySize -Sum).Sum/1MB)
    Write-Host "  Cerrando suite ASUS + SonicStudio + SoundKeeper (~${mb} MB)..." -ForegroundColor DarkCyan
    foreach ($ap in $asusProcs) {
        try { Start-Process cmd.exe -ArgumentList '/c', "taskkill /F /T /PID $($ap.Id) >nul 2>nul" -WindowStyle Hidden } catch {}
    }
    if (Get-ScheduledTask -TaskName 'Cocobot ASUS Quiet' -ErrorAction SilentlyContinue) {
        try { schtasks /Run /TN 'Cocobot ASUS Quiet' 2>$null | Out-Null } catch {}
    }
}

function Get-LlamaInstallInfo {
    param([string]$InstallName)
    switch ($InstallName) {
        "stable" { return @{ Name = "stable"; DirName = "llama-cpp"; Label = "estable" } }
        "latest" { return @{ Name = "latest"; DirName = "llama-cpp-latest"; Label = "pruebas" } }
        "ik_llama" { return @{ Name = "ik_llama"; DirName = "ik_llama-cpp"; Label = "ik_llama.cpp" } }
        "beellama" { return @{ Name = "beellama"; DirName = "beellama\bin"; Label = "BeeLlama.cpp DFlash+TurboQuant" } }
        default { throw "Valor invalido para `$useLlamaInstall`: '$InstallName'. Usa 'stable', 'latest', 'ik_llama' o 'beellama'." }
    }
}

$llamaInstall = Get-LlamaInstallInfo -InstallName $useLlamaInstall

Write-Host "[0] Tailscale: se arrancara en la pestana WSL del gateway" -ForegroundColor DarkCyan
Write-Host ""

# 1. Comprobar y arrancar llama-server
if ($useModel -eq "qwen38_27b_unsloth_q6k_mtp") {

    $modelLabel    = "Qwen3.8-27B Unsloth Q6_K MTP"
    $modelSize     = "20.4 GiB (UD-Q6_K, Dynamic 3.0), MTP integrado, vision+thinking medium, KV K Q8_0 / V Q5_1 + draft KV F16, ctx 140k"
    $ctxSize       = "140000"
} elseif ($useModel -eq "qwen38_27b_unsloth_q6k_dflash2") {
    # A/B vs MTP: mismo target, drafter DFlash2 externo (incoai Q4_K_M).
    # load_mtp=false (no hay draft-mtp en spec-type) -> la capa MTP blk.64 entera
    # se marca TENSOR_SKIP y NO se asigna memoria: ~400 MiB liberados vs MTP.
    # La primera carga a 140k revelo dos cosas: faltaba aplicar q8_0/q5_1 en la
    # rama DFlash2 y WDDM llego a usar 4.1 GiB de RAM compartida. Con el KV ya
    # cuantizado, 140k quedo justo (31.3/32.6 GiB tras uso real) -> 130k para
    # dejar ~1.5 GiB de margen para buffers transitorios y cuadros CUDA.
    # Draft KV DFlash2 = ventana fija 2048 (~200 MiB), no escala con ctx.
    $modelLabel    = "Qwen3.8-27B Unsloth Q6_K + DFlash2 Q4_K_M"
    $modelSize     = "20.4 GiB target + 1.1 GiB drafter, vision+thinking medium, KV K Q8_0 / V Q5_1, ctx 130k"
    $ctxSize       = "130000"
} elseif ($useModel -eq "qwen38_27b_nvfp4_q8attn_mtp") {
    $modelLabel    = "Qwen3.8-27B NVFP4-MTP-Q8attn (utautako)"
    $modelSize     = "17.8 GiB, MTP integrado, FFN NVFP4 + atencion/DeltaNet Q8_0, vision+thinking medium, KV K Q8_0 / V Q5_1 + draft KV F16, ctx 230k (margen VRAM)"
    $ctxSize       = "230000"
} elseif ($useModel -eq "gemma4") {
    $modelLabel    = "Gemma 4 31B-it UD-Q4_K_XL"
    $modelSize     = "17.5 GB, vision+thinking"
    $ctxSize       = "100000"
} elseif ($useModel -eq "ignis_27b_nvfp4") {
    # Engine ignis (gpillon) 0.10.0: specialize en Qwen3.8; NVFP4 + DFlash2 + KV hq-e8-2b
    $modelLabel    = "Qwen3.8-27B NVFP4 full + DFlash2 (ignis)"
    $modelSize     = "18.1 GiB NVFP4 con drafter injertado, KV hq-e8-2b (9,2 KB/tok), ctx nativo 262144 sin YaRN, :8097"
    $ctxSize       = "262144"
} elseif ($useModel -eq "qwen38_flashnext_nvfp4") {
    if ($activeStrataProfile -in @("basalt","basalt-mxfp8","basalt-uncensored","basalt-mxfp8-uncensored")) {
        # 2026-12-08 (Cocobot): el banner lee el drafter real de basalt_config.json (engine.drafter); sin key = default del motor (dflash2)
        $basaltCfgName = if ($activeStrataProfile -eq "basalt-mxfp8") { "basalt_config-mxfp8.json" } elseif ($activeStrataProfile -eq "basalt-mxfp8-uncensored") { "basalt_config-mxfp8-uncensored.json" } elseif ($activeStrataProfile -eq "basalt-uncensored") { "basalt_config-uncensored.json" } else { "basalt_config.json" }
        $basaltCfgFile = Join-Path $openclawRoot "basalt\$basaltCfgName"
        $basaltDrafter = "dflash2"
        try {
            $basaltCfg = Get-Content $basaltCfgFile -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($basaltCfg.engine.drafter) { $basaltDrafter = [string]$basaltCfg.engine.drafter }
        } catch { }
        $basaltDrafterNice = switch ($basaltDrafter.ToLowerInvariant()) { "mtp" { "MTP" } "dflash2" { "DFlash2" } default { $basaltDrafter } }
        $modelLabel    = if ($activeStrataProfile -eq "basalt-mxfp8") { "Qwen4-35B-A3B MXFP8 + $basaltDrafterNice (Basalt :8097)" } elseif ($activeStrataProfile -eq "basalt-mxfp8-uncensored") { "Qwen4-35B-A3B MXFP8 uncensored (vector) + $basaltDrafterNice (Basalt :8097)" } elseif ($activeStrataProfile -eq "basalt-uncensored") { "Qwen4-35B-A3B NVFP4 uncensored (vector) + $basaltDrafterNice (Basalt :8097)" } else { "Qwen4-35B-A3B NVFP4 + $basaltDrafterNice (Basalt :8097)" }
        $modelSize     = if ($activeStrataProfile -eq "basalt-mxfp8") { "~29 GiB VRAM MXFP8 (86% expertos residentes) + $basaltDrafterNice + PLE NVMe, KV int8, vision GPU, ctx 512K" } elseif ($activeStrataProfile -eq "basalt-mxfp8-uncensored") { "~29 GiB VRAM MXFP8 (86% expertos residentes) + $basaltDrafterNice + PLE NVMe, KV int8, vision GPU, ctx 512K" } else { "18.9 GiB CUDA + $basaltDrafterNice + PLE NVMe, KV int8, vision GPU, ctx 512K" }
        $ctxSize       = "524288"
    } elseif ($activeStrataProfile -eq "qwen4") {
        $modelLabel    = "Qwen4-35B-A3B UD-Q4_K_XL (llama.cpp :8097)"
        $modelSize     = "35B MoE (3B activos), UD-Q4_K_XL, vision+thinking, KV Q8_0/Q5_1 + draft MTP, ctx 262K"
        $ctxSize       = "262144"
    } else {
        $modelLabel    = "Qwen3.8-Flash-Next NVFP4-GPTQ (Strata)"
        $modelSize     = "5.6 GB native + 65 GB experts (NVFP4-GPTQ) + 48 GB PLE + 1.2 GB embd + 0.8 GB MTP + 0.9 GB vision, uncensor por control vector, low-RAM mode, ctx 262K"
        $ctxSize       = "262144"
    }
} else {
    throw "Perfil de modelo desconocido: '$useModel'. Perfiles validos: qwen38_27b_unsloth_q6k_mtp, qwen38_27b_unsloth_q6k_dflash2, qwen38_27b_nvfp4_q8attn_mtp, gemma4, qwen38_flashnext_nvfp4, ignis_27b_nvfp4."
}

# 2026-11-13 (Cocobot): ruta del perfil ignis (independiente de $useModel)
$ignisHome        = Join-Path $openclawRoot "ignis"
$ignisExe         = Join-Path $ignisHome "app\ignis-v0.10.0-x86_64-pc-windows-msvc\ignis-server.exe"
$ignisStartScript = Join-Path $ignisHome "start-ignis.cmd"
$ignisModelFile   = Join-Path $ignisHome "models\qwen3_8_27b_nvfp4full-v2.ninfer"
$ignisLogFile     = Join-Path $ignisHome "logs\ignis-server.log"
$ignisPort        = 8097

# Sampling params — single source of truth for both llama-server and broker restarts
# 2026-08-15: qwen38 = 1.0 (recomendación oficial Unsloth para 3.8 thinking-only;
# se probó 0.8 y se volvió al punto sintonizado oficial). Resto de perfiles: 0.6.
$env:OPENCLAW_LLAMA_TEMP = if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) { "1.0" } else { "0.6" }
$env:OPENCLAW_LLAMA_TOP_P = "0.95"
$env:OPENCLAW_LLAMA_TOP_K = "20"
$env:OPENCLAW_LLAMA_MIN_P = "0"
$env:OPENCLAW_LLAMA_PREDICT = "81920"
if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) {
    $env:OPENCLAW_LLAMA_PRESENCE_PENALTY = "0"
} else {
    $env:OPENCLAW_LLAMA_PRESENCE_PENALTY = "1.5"
}

# MTP (Multi-Token Prediction) — upstream llama.cpp mainline uses --spec-type draft-mtp.
# Requires a GGUF that includes MTP/NextN heads (integrados en el gguf de Qwen3.8).
$env:OPENCLAW_LLAMA_MTP_ENABLED = if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_nvfp4_q8attn_mtp")) { "1" } else { "0" }
# 2026-08-15: 3 (default llama.cpp) para qwen38 — con 65% acceptance y meanlen 2.5
# el 3er token draftado casi siempre se acepta (+5-12% TG). Resto de perfiles: 2.
$env:OPENCLAW_LLAMA_MTP_DRAFT_N_MAX = if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_nvfp4_q8attn_mtp")) { "3" } else { "2" }
$env:OPENCLAW_LLAMA_MTP_DRAFT_P_MIN = "0"

# Wallpaper Engine consume GPU en segundo plano y ralentiza la carga/inferencia
Stop-WallpaperEngine
# Steam consume 1-1.5 GiB de RAM que el presupuesto de expertos agradece (09/11)
Stop-Steam
# La NVIDIA App (GUI + overlay + contenedores) acumula ~500 MB desde el inicio de sesion (09/11)
Stop-NvidiaApp
# Nextcloud en pausa mientras Hermes corre; renace solo en el siguiente login (09/11)
Stop-Nextcloud
# FireStorm: solo se cierra la bandeja; el OC de la 5090 queda en el driver (09/11)
Stop-FireStorm
# Suite ASUS (Armoury Crate/AI Suite sesion) + SonicStudio + SoundKeeper (10/11)
Stop-AsusSuite

Write-Host "[1/6] Comprobando llama-server ($modelLabel)..." -ForegroundColor Yellow

$llamaRoot       = Join-Path $openclawRoot $llamaInstall.DirName
$llamaServerExe  = Join-Path $llamaRoot "llama-server.exe"
if ($useModel -eq "qwen38_27b_unsloth_q6k_mtp") {

    $modelFile    = Join-Path $openclawRoot "models\qwen38-27b\Qwen3.8-27B-UD-Q6_K.gguf"
    $mmProjFile   = Join-Path $openclawRoot "models\qwen38-27b\mmproj-BF16.gguf"
} elseif ($useModel -eq "qwen38_27b_unsloth_q6k_dflash2") {
    $modelFile    = Join-Path $openclawRoot "models\qwen38-27b\Qwen3.8-27B-UD-Q6_K.gguf"
    $mmProjFile   = Join-Path $openclawRoot "models\qwen38-27b\mmproj-BF16.gguf"
    $draftModelFile = Join-Path $openclawRoot "models\qwen38-27b\Qwen3.8-27B-DFlash2-Q4_K_M.gguf"
} elseif ($useModel -eq "qwen38_27b_nvfp4_q8attn_mtp") {
    $modelFile    = Join-Path $openclawRoot "models\qwen38-27b\Qwen3.8-27B-NVFP4-MTP-Q8attn.gguf"
    $mmProjFile   = Join-Path $openclawRoot "models\qwen38-27b\mmproj-BF16.gguf"
} elseif ($useModel -eq "gemma4") {
    $modelFile    = Join-Path $openclawRoot "models\gemma4-31b\gemma-4-31B-it-UD-Q4_K_XL.gguf"
    $mmProjFile   = Join-Path $openclawRoot "models\gemma4-31b\mmproj-BF16.gguf"
} elseif ($useModel -eq "qwen38_flashnext_nvfp4") {
    # Strata NVFP4: no usa llama-server, usa su propio servidor en :8097
    # 2026-10-17: pack qwen-nvfp4-gptq (los ficheros de orca se eliminaron al migrar)
    $modelFile    = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\models\qwen-nvfp4-gptq\qwen-nvfp4-gptq-dense.gguf"
    $mmProjFile   = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\models\mmproj-Qwen3.8-Flash-Next-BF16.gguf"
    $pleFile      = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\models\qwen-nvfp4-gptq\ple-fp8.gguf"
    $embdFile     = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\models\qwen-nvfp4-gptq\token-embd-bf16.gguf"
    $expertsDir   = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\models\qwen-nvfp4-gptq\pack"
    $mtpDir       = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\models\qwen-nvfp4-gptq\mtp"
    $strataExe    = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\engine\strata.exe"
    $strataConfig = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\config\cocobot.json"
    $strataStartScript = Join-Path $openclawRoot "strata-nvfp4\strata-nvfp4\start-cocobot.cmd"
    $strataPort   = 8097
    # start-cocobot.cmd fija la key con la que arranca el servidor: es la fuente de verdad
    $strataApiKeyPath = Join-Path $env:USERPROFILE ".hermes\secrets\strata-api-key"
    $strataApiKey = $null
    if (Test-Path $strataStartScript) {
        $keyMatch = Select-String -Path $strataStartScript -Pattern 'STRATA_API_KEY=([^"\s]+)' | Select-Object -First 1
        if ($keyMatch) { $strataApiKey = $keyMatch.Matches[0].Groups[1].Value }
    }
    if ($strataApiKey) {
        $savedKey = Get-Content $strataApiKeyPath -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($savedKey -ne $strataApiKey) {
            New-Item -ItemType Directory -Path (Split-Path $strataApiKeyPath) -Force | Out-Null
            $strataApiKey | Set-Content $strataApiKeyPath -Encoding ASCII
        }
    }
    # Muestreo por defecto de Strata (2026-10-06). Sin bloque "sampling" Strata decodifica en
    # greedy si la peticion no manda temperatura (Hermes no la manda) -> bucles en razonamientos
    # largos. Valores recomendados por Qwen para thinking. Se aplican a cocobot.json en cada
    # arranque, asi tambien los usa el broker cuando relanza Strata.
    $strataSampling = [ordered]@{ temperature = 1.0; top_p = 0.95; top_k = 20 }
    # 2026-10-25: perfiles Strata. config\cocobot-normal.json (sin control vector uncensor;
    # evita la degeneracion del thinking en contexto largo) y config\cocobot-uncensored.json.
    # El perfil activo vive en config\strata-profile.txt; start-cocobot.cmd copia el perfil
    # a cocobot.json en CADA lanzamiento (este script y el broker) -> mismos parametros siempre.
    $strataCfgDir = Split-Path $strataConfig
    $strataProfileFile = Join-Path $strataCfgDir "strata-profile.txt"
    Write-Host "  Perfil :8097: $activeStrataProfile" -ForegroundColor DarkCyan
    $strataProfileConfigs = @(Get-ChildItem -Path $strataCfgDir -Filter "cocobot-*.json" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^cocobot-(normal|uncensored)\.json$' } | ForEach-Object { $_.FullName })
    foreach ($pcfg in $strataProfileConfigs) {
        $cfgJson = Get-Content $pcfg -Raw | ConvertFrom-Json
        $cur = $cfgJson.sampling
        $same = $cur -and ($cur.temperature -eq $strataSampling.temperature) -and ($cur.top_p -eq $strataSampling.top_p) -and ($cur.top_k -eq $strataSampling.top_k)
        if (-not $same) {
            $cfgJson | Add-Member -NotePropertyName sampling -NotePropertyValue ([pscustomobject]$strataSampling) -Force
            $cfgJson | ConvertTo-Json -Depth 10 | Set-Content $pcfg -Encoding UTF8
            Write-Host "  Strata sampling por defecto -> temp 1.0, top_p 0.95, top_k 20 ($(Split-Path $pcfg -Leaf))" -ForegroundColor DarkCyan
        }
    }
} elseif ($useModel -eq "ignis_27b_nvfp4") {
    # ignis: servidor propio en :8097 (rutas en el bloque $ignis* de arriba)
    $modelFile    = $ignisModelFile
} else {
    throw "Perfil de modelo desconocido: '$useModel'."
}
$llamaPort = 30000

if ($useModel -eq "ignis_27b_nvfp4") {
    # ignis: engine propio en :8097 (igual contrato que Strata para el broker/WSL)
    if (-not (Test-Path $ignisExe)) {
        Write-Host "[!] No se encuentra ignis-server.exe en $ignisExe" -ForegroundColor Red
    }
    elseif (-not (Test-Path $ignisModelFile)) {
        Write-Host "[!] No se encuentra el artefacto ignis en $ignisModelFile" -ForegroundColor Red
    }
    else {
        # 2026-11-13: si Strata ocupa :8097, pararlo primero (si no, ignis no
        # puede bind y Strata quedaria huérfano en el puerto).
        $ignisProc = Get-Process -Name "ignis-server" -ErrorAction SilentlyContinue
        if (-not $ignisProc) {
            $strataState0 = Get-StrataState -Port $ignisPort
            if ($strataState0 -ne "down") {
                Write-Host "  Parando Strata (ocupa :$ignisPort)..." -ForegroundColor Yellow
                Stop-Strata -Port $ignisPort
            }
        }
        $ignisKeyFile = Join-Path $env:USERPROFILE ".hermes\secrets\strata-api-key"
        $ignisKey = if (Test-Path $ignisKeyFile) { (Get-Content $ignisKeyFile -TotalCount 1).Trim() } else { $null }
        if ($ignisProc) {
            Write-Host "[OK] ignis ya esta corriendo en puerto $ignisPort" -ForegroundColor Green
        }
        else {
            Write-Host "[X] ignis no esta corriendo. Iniciando... ($modelLabel)" -ForegroundColor Red
            Write-Host "  Artefacto: $ignisModelFile" -ForegroundColor Gray
            if ($useWTTabs) {
                wt.exe -w 0 new-tab --title "ignis Server :$ignisPort" -- cmd /c "`"$ignisStartScript`" & exit 0"
            }
            else {
                Start-Process cmd.exe -ArgumentList "/c", "`"$ignisStartScript`"" -WindowStyle Minimized
            }
            Write-Host "  ignis lanzado (modelo 18.1 GiB se carga en 1-3 min; log: $ignisLogFile)" -ForegroundColor Gray
            $llamaNeedsWarmup = $true
        }
    }
}
elseif ($useModel -eq "qwen38_flashnext_nvfp4") {
    # Strata NVFP4: arranca su propio servidor en lugar de llama-server
    if (-not (Test-Path $strataExe)) {
        Write-Host "[!] No se encuentra strata.exe en $strataExe" -ForegroundColor Red
    }
    elseif (-not (Test-Path $strataConfig)) {
        Write-Host "[!] No se encuentra la config de Strata en $strataConfig" -ForegroundColor Red
    }
    elseif (-not (Test-Path $modelFile)) {
        Write-Host "[!] No se encuentra el modelo GGUF en $modelFile" -ForegroundColor Red
    }
    elseif (-not (Test-Path $mmProjFile)) {
        Write-Host "[!] No se encuentra el mmproj en $mmProjFile" -ForegroundColor Red
    }
    elseif (-not (Test-Path $pleFile)) {
        Write-Host "[!] No se encuentra la tabla PLE en $pleFile" -ForegroundColor Red
    }
    elseif (-not (Test-Path $embdFile)) {
        Write-Host "[!] No se encuentran los embeddings en $embdFile" -ForegroundColor Red
    }
    elseif (-not (Test-Path $expertsDir)) {
        Write-Host "[!] No se encuentra el directorio de expertos en $expertsDir" -ForegroundColor Red
    }
    elseif (-not (Test-Path $mtpDir)) {
        Write-Host "[!] No se encuentra el directorio MTP en $mtpDir" -ForegroundColor Red
    }
    elseif (-not (Test-Path $strataStartScript)) {
        Write-Host "[!] No se encuentra $strataStartScript" -ForegroundColor Red
    }
    elseif (-not $strataApiKey) {
        Write-Host "[!] No se encuentra STRATA_API_KEY en $strataStartScript" -ForegroundColor Red
    }
    else {
        $strataLogFile = if ($activeStrataProfile -in @("basalt","basalt-mxfp8","basalt-uncensored","basalt-mxfp8-uncensored")) { Join-Path $openclawRoot "basalt\serve.log" } elseif ($activeStrataProfile -eq "qwen4") { Join-Path $openclawRoot "models\qwen4-35b-a3b\llama-server.log" } else { Join-Path (Split-Path $strataStartScript) "strata.log" }
        $engineTitle8097 = if ($activeStrataProfile -eq "basalt-mxfp8") { "Basalt (Qwen4 MXFP8)" } elseif ($activeStrataProfile -eq "basalt-mxfp8-uncensored") { "Basalt (Qwen4 MXFP8 uncensored)" } elseif ($activeStrataProfile -eq "basalt-uncensored") { "Basalt (Qwen4 uncensored)" } elseif ($activeStrataProfile -eq "basalt") { "Basalt (Qwen4)" } elseif ($activeStrataProfile -eq "qwen4") { "Qwen4 (llama.cpp)" } else { "Strata" }
        # El gateway WSL llega a Strata por la IP del host: necesita regla de entrada como la de :30000
        if (-not (Get-NetFirewallRule -DisplayName "Strata Server" -ErrorAction SilentlyContinue)) {
            Write-Host "  Creando regla de firewall para :$strataPort (acceso desde WSL)..." -ForegroundColor DarkCyan
            $fwCmd = "New-NetFirewallRule -DisplayName 'Strata Server' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $strataPort | Out-Null"
            $isAdminNow = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            if ($isAdminNow) { Invoke-Expression $fwCmd }
            else { Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -Command $fwCmd" -WindowStyle Hidden -Wait }
        }
        # 2026-11-13: si ignis-server ocupa :8097, pararlo primero (si no,
        # start-cocobot.cmd no logra bind y Strata arranca a medias).
        $ignisProcs = Get-Process -Name "ignis-server" -ErrorAction SilentlyContinue
        if ($ignisProcs) {
            Write-Host "  Parando ignis-server (ocupa :$strataPort)..." -ForegroundColor Yellow
            $ignisProcs | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
            for ($i = 0; $i -lt 15; $i++) {
                if (-not (Get-Process -Name "ignis-server" -ErrorAction SilentlyContinue)) { break }
                Start-Sleep -Seconds 2
            }
        }
        $strataState = Get-StrataState -Port $strataPort

        if ($strataState -eq "loaded") {
            Write-Host "[OK] Servidor $engineTitle8097 ya esta corriendo en puerto $strataPort" -ForegroundColor Green
        }
        else {
            if ($strataState -eq "dead") {
                Write-Host "[!] El servidor $engineTitle8097 responde en :$strataPort pero el motor no esta cargado. Reiniciando..." -ForegroundColor Yellow
                Stop-Strata -Port $strataPort
            }
            # 2026-10-10: vaciar working sets de procesos no criticos ANTES de lanzar
            # Strata -> mas "RAM available" cuando el motor decide el budget.
            # Las paginas van a standby (se recuperan solas al tocar cada app); no cierra nada.
            try {
                if (-not ('CocoTrimmer' -as [type])) {
                    Add-Type -TypeDefinition 'using System;using System.Runtime.InteropServices;public class CocoTrimmer{[DllImport("psapi.dll")]public static extern bool EmptyWorkingSet(IntPtr hProcess);}' -ErrorAction Stop
                }
                $trimDeny = @('System','Idle','Secure System','Memory Compression','Registry','smss','csrss','wininit','winlogon','services','lsass','fontdrvhost','strata','strata-vision','basalt','basalt-vision','MsMpEng','NvContainer','nvcontainer','RtkAudUService','dwm','powershell','pwsh')
                $trimOk = 0
                foreach ($tp in (Get-Process -ErrorAction SilentlyContinue)) {
                    if ($trimDeny -contains $tp.ProcessName) { continue }
                    try { if ([CocoTrimmer]::EmptyWorkingSet($tp.Handle)) { $trimOk++ } } catch {}
                }
                Write-Host "  Working-set trim: $trimOk procesos liberados para el budget de Strata" -ForegroundColor DarkGray
            } catch {
                Write-Host "  Working-set trim no disponible: $($_.Exception.Message)" -ForegroundColor DarkGray
            }
            Write-Host "[X] Servidor $engineTitle8097 no esta corriendo. Iniciando..." -ForegroundColor Red
            Write-Host "  Modelo: $modelLabel ($modelSize)" -ForegroundColor Gray
            Write-Host "  Contexto: $ctxSize tokens" -ForegroundColor Gray
            if ($useWTTabs) {
                wt.exe -w 0 new-tab --title "$engineTitle8097 Server :$strataPort" -- cmd /c "`"$strataStartScript`" & exit 0"
            }
            else {
                Start-Process cmd.exe -ArgumentList "/c", "`"$strataStartScript`"" -WindowStyle Minimized
            }
            Write-Host "  $engineTitle8097 lanzado (modelo se carga en segundo plano, 1-3 min)" -ForegroundColor Gray
            Write-Host "  Log: $strataLogFile" -ForegroundColor Gray
            $llamaNeedsWarmup = $true
        }
    }
}
elseif (-not (Test-Path $llamaServerExe)) {
    Write-Host "[!] No se encuentra llama-server.exe en $llamaServerExe" -ForegroundColor Red
}
elseif (-not (Test-Path $modelFile)) {
    Write-Host "[!] No se encuentra el modelo GGUF en $modelFile" -ForegroundColor Red
}
elseif ($useModel -eq "qwen38_27b_unsloth_q6k_dflash2" -and -not (Test-Path $draftModelFile)) {
    Write-Host "[!] No se encuentra el draft DFlash GGUF en $draftModelFile" -ForegroundColor Red
}
else {
    $llamaRunning = $false
    try { $null = Invoke-RestMethod -Uri "http://localhost:${llamaPort}/health" -Method Get -TimeoutSec 3 -ErrorAction Stop; $llamaRunning = $true } catch {}

    if ($llamaRunning) {
        Write-Host "[OK] llama-server ya esta corriendo en puerto $llamaPort" -ForegroundColor Green
    }
    else {
        Write-Host "[X] llama-server no esta corriendo. Iniciando..." -ForegroundColor Red
        Write-Host "  Modelo: $modelLabel ($modelSize)" -ForegroundColor Gray
        Write-Host "  Instalacion llama.cpp: $($llamaInstall.Name) ($($llamaInstall.Label))" -ForegroundColor Gray
        Write-Host "  Contexto: $ctxSize tokens" -ForegroundColor Gray
        $llamaLogFile = Join-Path $openclawRoot "llama-server.log"
        $slotCachePath = Join-Path $openclawRoot "slot-cache"
        if (-not (Test-Path $slotCachePath)) { New-Item -ItemType Directory -Path $slotCachePath -Force | Out-Null }
        $llamaLaunchEnv = @{}
        $llamaArgs = @(
            "--model",               $modelFile,
            "--alias",               $(if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) { "qwen3.8-27b,$useModel" } else { "gemma4-31b,$useModel" }),
            "--mmproj",              $mmProjFile,
            "--ctx-size",            $ctxSize,
            "--slot-save-path",      $slotCachePath,
            "--n-gpu-layers",        "99",
            "--flash-attn",          "on",
            "--batch-size",          "2048",
            "--host",                "0.0.0.0",
            "--port",                $llamaPort,
            "--cont-batching",
            "--log-file",            $llamaLogFile
        )
        # Model-specific flags
        if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) {
            $ubatchSize = "1024"
            $llamaArgs += @("--ubatch-size", $ubatchSize)
            $llamaArgs += @("--jinja")
            $llamaArgs += @("--reasoning", "on")
            if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) { $llamaArgs += @("--reasoning-preserve") }
            $llamaArgs += @("--image-min-tokens", "1024")
            $llamaArgs += @("--image-max-tokens", "1024")
            $llamaArgs += @("--presence-penalty", $env:OPENCLAW_LLAMA_PRESENCE_PENALTY)
            $llamaArgs += @("--min-p", $env:OPENCLAW_LLAMA_MIN_P)
            $llamaArgs += @("--predict", $env:OPENCLAW_LLAMA_PREDICT)
            $llamaArgs += @("--temp", $env:OPENCLAW_LLAMA_TEMP, "--top-p", $env:OPENCLAW_LLAMA_TOP_P, "--top-k", $env:OPENCLAW_LLAMA_TOP_K)
            # llama.cpp usa LLAMA_ARG_CHAT_TEMPLATE_KWARGS. No se pasa el JSON como
            # argumento CLI porque cmd.exe consume sus comillas al lanzar la pestana.
            # Default qwen38: xhigh (calidad prioritaria; debe coincidir con el broker).
            $chatTemplateKwargs = '{"enable_thinking":true,"preserve_thinking":true,"reasoning_effort":"xhigh"}'
            $env:LLAMA_ARG_CHAT_TEMPLATE_KWARGS = $chatTemplateKwargs
            $llamaLaunchEnv["LLAMA_ARG_CHAT_TEMPLATE_KWARGS"] = $chatTemplateKwargs
            $llamaArgs += @("--no-prefill-assistant")
            # MTP keeps draft state per slot, breaking ik_llama's KV unification.
            # Force parallel=1 when MTP active on ik_llama to avoid KV exhaustion.
            $useMtp = ($env:OPENCLAW_LLAMA_MTP_ENABLED -eq "1")
            if ($useModel -eq "qwen38_27b_unsloth_q6k_dflash2" -or $useMtp) {
                # DFlash2/MTP mantienen estado draft por slot -> 1 slot.
                $llamaArgs += @("--parallel", "1")
            } else {
                $llamaArgs += @("--parallel", "2")
            }
            if ($useLlamaInstall -eq "ik_llama") {
                # ik_llama unifies KV across slots by default (n_ctx is total, not per-slot).
                # Lacks --kv-unified / --no-cache-idle-slots; checkpoint flag is renamed.
                $llamaArgs += @("--ctx-checkpoints", "32", "--ctx-checkpoints-interval", "1024", "--cache-ram", "16384", "--no-context-shift")
            } elseif ($useMtp -or $useModel -eq "qwen38_27b_unsloth_q6k_dflash2") {
                # Mainline MTP/DFlash2: keep checkpoints dense enough for rollback while
                # retaining a broader span of long agentic histories within the 32-checkpoint limit.
                # --cache-ram bounds the secondary prompt cache; live slot checkpoints use process RAM.
                # --kv-unified is mainline-only and compatible with MTP (single shared KV pool).
                $promptCacheRam = "32768"
                $llamaArgs += @("--kv-unified", "--ctx-checkpoints", "32", "--checkpoint-min-step", "2048", "--cache-ram", $promptCacheRam, "--no-context-shift")
            } else {
                $llamaArgs += @("--kv-unified", "--ctx-checkpoints", "32", "--checkpoint-min-step", "1024", "--cache-ram", "16384", "--no-context-shift")
            }
            if ($useModel -eq "qwen38_27b_unsloth_q6k_dflash2") {
                # DFlash2 (mainline, b10658+): drafter externo incoai Q4_K_M + ngram-map-k4v.
                # n-max 5 (optimo medido; hard-cap 7 por block_size=8 del GGUF).
                # Sin draft-mtp en spec-type, load_mtp=false -> la capa MTP blk.64 no
                # se mapea en absoluto (TENSOR_SKIP en el loader): ~400 MiB vs MTP.
                $llamaArgs += @("--spec-type", "draft-dflash,ngram-map-k4v")
                $llamaArgs += @("--spec-draft-model", $draftModelFile)
                $llamaArgs += @("--spec-draft-ngl", "all")
                $llamaArgs += @("--spec-draft-n-max", "5")
                # Mantener el mismo KV cuantizado que el perfil MTP. Este flag debe vivir
                # aquí: la rama DFlash2 es exclusiva y no alcanza el bloque KV de MTP.
                # Sin estos flags llama.cpp usa el KV por defecto y derrama ~4 GiB a RAM.
                $llamaArgs += @("-ctk", "q8_0", "-ctv", "q5_1")
                Write-Host "  DFlash2 activado (draft Q4_K_M + ngram-map-k4v, n-max 5, KV q8_0/q5_1, capa MTP no cargada)" -ForegroundColor Cyan
            } elseif ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_nvfp4_q8attn_mtp")) {
                # Q6_K de Qwen3.8 -> KV K q8_0 / V q5_1 (mejor recall fino).
                $llamaArgs += @("-ctk", "q8_0", "-ctv", "q5_1")
            }
            # MTP (Multi-Token Prediction) — upstream llama.cpp mainline draft-mtp mode.
            if ($env:OPENCLAW_LLAMA_MTP_ENABLED -eq "1") {
                if ($useLlamaInstall -eq "ik_llama") {
                    $llamaArgs += @("-mtp", "--draft-max", $env:OPENCLAW_LLAMA_MTP_DRAFT_N_MAX)
                    Write-Host "  MTP activado (-mtp --draft-max $($env:OPENCLAW_LLAMA_MTP_DRAFT_N_MAX))" -ForegroundColor Cyan
                } else {
                    $llamaArgs += @("--spec-type", "draft-mtp,ngram-mod", "--spec-draft-n-max", $env:OPENCLAW_LLAMA_MTP_DRAFT_N_MAX)
                    if ($env:OPENCLAW_LLAMA_MTP_DRAFT_P_MIN -ne "0") {
                        $llamaArgs += @("--spec-draft-p-min", $env:OPENCLAW_LLAMA_MTP_DRAFT_P_MIN)
                    }
                    $llamaArgs += @("--cache-type-k-draft", "f16", "--cache-type-v-draft", "f16")
                    $llamaArgs += @("--spec-default")
                    Write-Host "  MTP + ngram-mod activados (--spec-type draft-mtp,ngram-mod --spec-draft-n-max $($env:OPENCLAW_LLAMA_MTP_DRAFT_N_MAX), p-min $($env:OPENCLAW_LLAMA_MTP_DRAFT_P_MIN), draft KV F16 + --spec-default)" -ForegroundColor Cyan
                }
            }
        }
        if ($useModel -eq "gemma4") {
            $llamaArgs += @("--ubatch-size", "512")
            $llamaArgs += @("--jinja")
            $llamaArgs += @("-ctk", "f16", "-ctv", "f16", "--repeat-penalty", "1.1")
            $llamaArgs += @("--no-mmap")
            $llamaArgs += @("--ctx-checkpoints", "8")
        }
        if ($useWTTabs) {
            $llamaCmd = ((@($llamaServerExe) + $llamaArgs) | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' '
            $launchScript = Join-Path $openclawRoot "llama-launch.cmd"
            $launchLines = @("@echo off")
            foreach ($kv in $llamaLaunchEnv.GetEnumerator()) {
                $launchLines += "set $($kv.Key)=$($kv.Value)"
            }
            $launchLines += "$llamaCmd"
            $launchLines | Set-Content $launchScript -Encoding ASCII
            wt.exe -w 0 new-tab --title "llama-server :$llamaPort" -- cmd /c "`"$launchScript`" & exit 0"
        } else {
            Start-Process $llamaServerExe -ArgumentList $llamaArgs -WindowStyle Minimized
        }
        $llamaNeedsWarmup = $true
        Write-Host "  llama-server lanzado (modelo se carga en segundo plano)" -ForegroundColor Gray
        Write-Host "  Log: $llamaLogFile" -ForegroundColor Gray
    }
}
Write-Host ""

# -LlamaOnly: detenernos aqui. El resto (gateway, desktop backend, broker,
# WebUI, port proxies...) no se toca.
if ($LlamaOnly) {
    $isStrata = $useModel -eq "qwen38_flashnext_nvfp4"
    $isIgnis = $useModel -eq "ignis_27b_nvfp4"
    if ($llamaNeedsWarmup) {
        $serverName = if ($isStrata) { "Strata" } elseif ($isIgnis) { "ignis" } else { "llama-server" }
        Write-Host "  Esperando a que $serverName cargue el modelo..." -ForegroundColor Yellow
        $maxWait = 300
        $waited = 0
        $llamaReady = $false
        while ($waited -lt $maxWait) {
            Start-Sleep -Seconds 3
            $waited += 3
            try {
                if ($isStrata) {
                    if ((Get-StrataState -Port $strataPort) -ne "loaded") { throw "not loaded" }
                } elseif ($isIgnis) {
                    $null = Invoke-RestMethod -Uri "http://localhost:${ignisPort}/v1/models" -Headers @{ Authorization = "Bearer $ignisKey" } -TimeoutSec 3 -ErrorAction Stop
                } else {
                    $null = Invoke-RestMethod -Uri "http://localhost:${llamaPort}/health" -Method Get -TimeoutSec 3 -ErrorAction Stop
                }
                $llamaReady = $true
                break
            } catch {}
            if ($waited % 15 -eq 0) {
                Write-Host "  Cargando modelo... ($waited s)" -ForegroundColor Gray
            }
        }
        if (-not $llamaReady) {
            $logHint = if ($isStrata) { $strataLogFile } elseif ($isIgnis) { $ignisLogFile } else { $llamaLogFile }
            Write-Host "[!] $serverName no ha respondido en $maxWait s; revisa el log: $logHint" -ForegroundColor Yellow
        }
        elseif ($isStrata) {
            Write-Host "[OK] Strata listo (puerto $strataPort)" -ForegroundColor Green
        }
        elseif ($isIgnis) {
            Write-Host "[OK] ignis listo (puerto $ignisPort)" -ForegroundColor Green
        }
        else {
            Invoke-LlamaWarmup -Port $llamaPort
        }
    }
    else {
        # Server ya corria antes de lanzar: verificar que sea del perfil seleccionado.
        # /v1/models devuelve id=alias principal; el perfil va en .aliases.
        $mismatch = $false
        $runningIds = @()
        try {
            if ($isStrata) {
                $models = Invoke-RestMethod -Uri "http://localhost:${strataPort}/v1/models" -Headers @{ Authorization = "Bearer $strataApiKey" } -Method Get -TimeoutSec 10
            } elseif ($isIgnis) {
                $models = Invoke-RestMethod -Uri "http://localhost:${ignisPort}/v1/models" -Headers @{ Authorization = "Bearer $ignisKey" } -Method Get -TimeoutSec 10
            } else {
                $models = Invoke-RestMethod -Uri "http://localhost:${llamaPort}/v1/models" -Method Get -TimeoutSec 10
            }
            $runningIds = @($models.data | ForEach-Object { @($_.id); @($_.aliases) } | Where-Object { $_ })
            $expectedAlias8097 = if ($activeStrataProfile -in @("qwen4","basalt","basalt-mxfp8","basalt-uncensored","basalt-mxfp8-uncensored")) { "qwen4-35b" } else { "qwen3.8-flash-next-nvfp4" }
            $mismatch = -not ($useModel -in $runningIds -or (($isStrata -or $isIgnis) -and ($expectedAlias8097 -in $runningIds -or "qwen3.8-flash-next-nvfp4" -in $runningIds)))
        } catch {
            Write-Host "  [!] No se pudo consultar /v1/models para verificar el perfil" -ForegroundColor Yellow
        }
        if ($mismatch) {
            Write-Host "[!] El servidor corriendo NO es el perfil seleccionado" -ForegroundColor Yellow
            Write-Host "    Corriendo: $($runningIds -join ', ')" -ForegroundColor Yellow
            Write-Host "    Pedido:   $useModel" -ForegroundColor Yellow
            Write-Host "    Detenlo y reejecuta este acceso directo." -ForegroundColor Yellow
        }
        else {
            Write-Host "[OK] El servidor corriendo ya es el perfil seleccionado ($useModel)" -ForegroundColor Green
        }
    }
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Magenta
    if ($isStrata) {
        Write-Host "  Solo Strata Server" -ForegroundColor Magenta
        Write-Host "  http://localhost:$strataPort  ($modelLabel)" -ForegroundColor Gray
        Write-Host "  API Key en ~/.hermes/secrets/strata-api-key" -ForegroundColor Gray
        Write-Host "  Para detenerlo: cierra la pestana 'Strata Server' o taskkill /F /IM strata.exe /IM strata-vision.exe" -ForegroundColor Gray
    }
    elseif ($isIgnis) {
        Write-Host "  Solo ignis Server" -ForegroundColor Magenta
        Write-Host "  http://localhost:$ignisPort  ($modelLabel)" -ForegroundColor Gray
        Write-Host "  API Key en ~/.hermes/secrets/strata-api-key" -ForegroundColor Gray
        Write-Host "  Para detenerlo: taskkill /F /IM ignis-server.exe" -ForegroundColor Gray
    }
    else {
        Write-Host "  Solo llama-server" -ForegroundColor Magenta
        Write-Host "  http://localhost:$llamaPort  ($modelLabel)" -ForegroundColor Gray
        Write-Host "  Para detenerlo: Stop-Process -Name llama-server -Force" -ForegroundColor Gray
    }
    Write-Host "========================================" -ForegroundColor Magenta
    Write-Host ""
    [Environment]::Exit(0)
}

# Auto-patch: fix preflight token estimation for images (base64 over-count bug)
$patchFile = "/root/.hermes/hermes-agent/agent/model_metadata.py"
$patchCheck = wsl.exe -d Ubuntu -- grep -c '_estimate_messages_chars' $patchFile 2>$null
if ($patchCheck -eq "0" -or -not $patchCheck) {
    $patchScript = @'
import sys
filepath = "/root/.hermes/hermes-agent/agent/model_metadata.py"
with open(filepath, "r") as f:
    content = f.read()
old = "    if messages:\n        total_chars += sum(len(str(msg)) for msg in messages)"
new = """    if messages:
        total_chars += _estimate_messages_chars(messages)"""
if old in content:
    # Also inject the helper function after the closing of estimate_request_tokens_rough
    helper = '''

def _estimate_messages_chars(messages):
    """Estimate char count for messages, treating images as ~6400 chars (~1600 tokens).

    Avoids counting raw base64 image data which massively over-estimates token usage.
    """
    _IMAGE_CHARS = 6400
    total = 0
    for msg in messages:
        content = msg.get("content", "")
        if isinstance(content, str):
            total += len(content)
        elif isinstance(content, list):
            for part in content:
                if isinstance(part, str):
                    total += len(part)
                elif isinstance(part, dict):
                    ptype = part.get("type", "")
                    if ptype in ("image_url", "input_image", "image"):
                        total += _IMAGE_CHARS
                    elif "text" in part:
                        total += len(part["text"])
                    else:
                        total += len(str(part))
        else:
            total += len(str(content))
        total += 20
    return total'''
    content = content.replace(old, new)
    # Insert helper after the function
    marker = "    return (total_chars + 3) // 4"
    idx = content.find(marker, content.find("estimate_request_tokens_rough"))
    if idx > 0:
        end = idx + len(marker)
        content = content[:end] + helper + content[end:]
    with open(filepath, "w") as f:
        f.write(content)
    print("OK")
else:
    print("SKIP")
'@
    $result = $patchScript | wsl.exe -d Ubuntu -- python3
    if ($result -eq "OK") {
        Write-Host "[PATCH] Fix preflight image token estimation aplicado" -ForegroundColor Cyan
    }
}

# Gateway WSL: launch Hermes gateway in a WSL tab
if ($useWTTabs) {
    $driveLetter = $PSScriptRoot.Substring(0,1).ToLower()
    $wslDir = "/mnt/$driveLetter" + ($PSScriptRoot.Substring(2) -replace '\\','/')
    Write-Host "  Lanzando Hermes gateway en pestana WSL..." -ForegroundColor DarkCyan
    $browserFlag = if ($useBrowserTool) { 'on' } else { 'off' }
    # 2026-10-10: Tailscale SIEMPRE on: el backend de Hermes Desktop (:9119) se usa
    # desde el Mac en otra red via tailnet, aunque el WebUI este desactivado.
    $tailscaleFlag = 'on'
    wt.exe -w 0 new-tab --title "Hermes Gateway (WSL)" -- wsl.exe -d Ubuntu -- bash -lc "cd '$wslDir' && USE_MODEL='$useModel' USE_BROWSER_TOOL='$browserFlag' USE_TAILSCALE='$tailscaleFlag' ./start-hermes-wsl.sh"
    Write-Host "[OK] Hermes gateway lanzado en pestana WSL" -ForegroundColor Green

    # Hermes Desktop backend: pestana propia con su propio ciclo de reinicio
    # (independiente del gateway; el update de la app Desktop puede matar este
    # proceso sin tocar el gateway, y viceversa).
    Write-Host "  Lanzando Hermes Desktop backend en pestana WSL..." -ForegroundColor DarkCyan
    wt.exe -w 0 new-tab --title "Hermes Desktop Backend (WSL)" -- wsl.exe -d Ubuntu -- bash -lc "cd '$wslDir' && DESKTOP_SERVE_PORT='$hermesDesktopPort' ./start-hermes-desktop-backend.sh"
    Write-Host "[OK] Hermes Desktop backend lanzado en pestana WSL" -ForegroundColor Green

    # Port proxy para Hermes Desktop (Windows app -> WSL hermes serve)
    $wslIp = (wsl.exe -d Ubuntu -- hostname -I).Trim().Split()[0]
    if ($wslIp) {
        Write-Host "  Configurando port proxy Hermes Desktop (WSL2 IP: $wslIp)..." -ForegroundColor DarkCyan
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $netshSetup = @"
netsh interface portproxy delete v4tov4 listenport=$hermesDesktopPort listenaddress=0.0.0.0 2>`$null
netsh interface portproxy add v4tov4 listenport=$hermesDesktopPort listenaddress=0.0.0.0 connectport=$hermesDesktopPort connectaddress=$wslIp
`$fw = netsh advfirewall firewall show rule name="Hermes Desktop Backend" 2>`$null
if (`$fw -notmatch 'Hermes Desktop Backend') { netsh advfirewall firewall add rule name="Hermes Desktop Backend" dir=in action=allow protocol=tcp localport=$hermesDesktopPort }
"@
        if ($isAdmin) {
            Invoke-Expression $netshSetup
        } else {
            $tmpScript = Join-Path ([System.IO.Path]::GetTempPath()) "hermes-desktop-portproxy-setup.ps1"
            $netshSetup | Set-Content $tmpScript -Encoding UTF8
            Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$tmpScript`"" -WindowStyle Hidden -Wait
            try { Remove-Item $tmpScript -Force } catch {}
        }
        Write-Host "  [OK] Hermes Desktop backend accesible en http://localhost:$hermesDesktopPort" -ForegroundColor Green
    } else {
        Write-Host "  [!] No se pudo obtener la IP de WSL2, Hermes Desktop no tendra port proxy" -ForegroundColor Yellow
    }

    # Chat tab: opens hermes TUI after llama-server is ready
    # Desactivado: no se usa. Descomentar estas 3 lineas para reactivarlo.
    # Write-Host "  Lanzando pestana de chat con Hermes..." -ForegroundColor DarkCyan
    # wt.exe -w 0 new-tab --title "Hermes Chat" -- wsl.exe -d Ubuntu -- bash -l "$wslDir/start-hermes-chat.sh"
    # Write-Host "[OK] Pestana de chat lanzada (esperara a llama-server)" -ForegroundColor Green
} else {
    Write-Host "  El gateway se lanzara desde WSL manualmente" -ForegroundColor Gray
}
Write-Host ""

# 3. Arrancar servidor Whisper
if ($useWhisper) {
    Write-Host "[2/6] Iniciando servidor Whisper local..." -ForegroundColor Yellow
    $whisperScript = Find-Script "whisper-server.py"
    $whisperProcess = $null

    if ($whisperScript) {
        $whisperRunning = $false
        try { $null = Invoke-RestMethod -Uri "http://localhost:8787/health" -Method Get -TimeoutSec 2 -ErrorAction Stop; $whisperRunning = $true } catch {}

        if ($whisperRunning) {
            Write-Host "[OK] Servidor Whisper ya esta corriendo" -ForegroundColor Green
        }
        else {
            $whisperProcess = Start-Process py -ArgumentList "-3.12", $whisperScript, "--model", "medium" -WindowStyle Hidden -PassThru
            Write-Host "[OK] Servidor Whisper lanzado (PID: $($whisperProcess.Id))" -ForegroundColor Green
        }
    }
    else {
        Write-Host "[!] whisper-server.py no encontrado" -ForegroundColor Yellow
    }
} else {
    Write-Host "[2/6] Servidor Whisper desactivado (useWhisper=false)" -ForegroundColor DarkGray
}
Write-Host ""

# 4. Arrancar broker local para ComfyUI
# 2026-11-02 (Cocobot): el broker solo se necesita para trabajo de GPU (ComfyUI / gpu-exec),
# asi que ya NO se arranca en el boot. Bajo demanda, sin UAC:
#   schtasks /Run /TN "Cocobot ComfyUI Broker"    (task elevada; esta es la via del agente)
# o a mano: restart-comfyui-broker.ps1 en ventana elevada. Poner $true para el modo antiguo.
$startBrokerOnBoot = $false
if ($startBrokerOnBoot) { Write-Host "[3/6] Iniciando broker local de ComfyUI..." -ForegroundColor Yellow }
$brokerScript = Find-Script "comfyui-broker.py"
$brokerWindowScript = Find-Script "start-comfyui-broker-window.ps1"
$brokerPython = "C:\ComfyUI\.venv\Scripts\python.exe"
$brokerLogFile = Join-Path $PSScriptRoot "comfyui-broker.log"
$brokerModelPathsConfig = Find-Script "comfyui-extra-model-paths.yaml"
$expectedBrokerComfyAppDir = "E:\Comfy-Desktop\ComfyUI-Installs\ComfyUI\ComfyUI"

if ($startBrokerOnBoot -and $brokerScript) {
    $brokerRunning = $false
    $brokerHealth = $null
    try {
        $brokerHealth = Invoke-RestMethod -Uri "http://localhost:${brokerPort}/health" -Method Get -TimeoutSec 2 -ErrorAction Stop
        $brokerRunning = (
            $brokerHealth.llama_profile -eq $useModel -and
            $brokerHealth.comfy_app_dir -eq $expectedBrokerComfyAppDir
        )
        if (-not $brokerRunning) {
            Write-Host "  Broker desactualizado: perfil=$($brokerHealth.llama_profile), ComfyUI=$($brokerHealth.comfy_app_dir)" -ForegroundColor Yellow
        }
    } catch {}

    if ($brokerRunning) {
        Write-Host "[OK] Broker de ComfyUI ya esta corriendo (puerto $brokerPort)" -ForegroundColor Green
    }
    else {
        # Kill stale processes on broker port
        $stalePids = netstat -ano | Select-String ":$brokerPort\s+.*LISTENING" | ForEach-Object {
            if ($_ -match '\s+(\d+)\s*$') { [int]$Matches[1] }
        } | Sort-Object -Unique
        foreach ($spid in $stalePids) {
            if ($spid -ne 0) {
                Write-Host "  Matando proceso stale PID $spid en puerto $brokerPort" -ForegroundColor Yellow
                try { Stop-Process -Id $spid -Force -ErrorAction SilentlyContinue } catch {}
            }
        }
        if ($stalePids.Count -gt 0) { Start-Sleep -Milliseconds 500 }

        if (-not (Test-Path $brokerPython)) {
            Write-Host "[!] No se encuentra el Python de ComfyUI: $brokerPython" -ForegroundColor Red
        }
        elseif (-not $brokerWindowScript -or -not (Test-Path $brokerWindowScript)) {
            Write-Host "[!] No se encuentra el lanzador visual del broker: $brokerWindowScript" -ForegroundColor Red
        }
        else {
            $env:OPENCLAW_BROKER_PORT = [string]$brokerPort
            $env:OPENCLAW_BROKER_HOST = "0.0.0.0"
            $env:OPENCLAW_BATCH_WAIT_SECONDS = "5"
            $env:OPENCLAW_BATCH_MAX = "20"
            $env:OPENCLAW_DEFAULT_GENERATION_TIMEOUT = "900"
            $env:OPENCLAW_KEEP_COMFY_RUNNING = "0"
            $env:OPENCLAW_COMFYUI_ROOT = "C:\ComfyUI"
            $env:OPENCLAW_COMFYUI_USER_DIR = "C:\ComfyUI\user"
            $env:OPENCLAW_COMFYUI_INPUT_DIR = "C:\ComfyUI\input"
            $env:OPENCLAW_COMFYUI_OUTPUT_DIR = "C:\ComfyUI\output"
            $env:OPENCLAW_COMFYUI_PYTHON = "C:\ComfyUI\.venv\Scripts\python.exe"
            $env:OPENCLAW_COMFYUI_APP_DIR = $expectedBrokerComfyAppDir
            if ($brokerModelPathsConfig -and (Test-Path $brokerModelPathsConfig)) { $env:OPENCLAW_COMFYUI_EXTRA_MODEL_PATHS_CONFIG = $brokerModelPathsConfig }
            $env:OPENCLAW_COMFYUI_HOST = "127.0.0.1"
                        $env:OPENCLAW_COMFYUI_PORT = "8000"
                        if ($useModel -eq "qwen38_flashnext_nvfp4") {
                            $env:OPENCLAW_USE_BACKEND = "llama-server"
                            $env:OPENCLAW_LLAMA_PORT = "8097"
                            $env:OPENCLAW_LLAMA_CTX_SIZE = "262144"
                            $strataApiKey = Get-Content (Join-Path $env:USERPROFILE ".hermes\secrets\strata-api-key") -ErrorAction SilentlyContinue
                            if ($strataApiKey) { $env:OPENCLAW_LLAMA_API_KEY = $strataApiKey }
                            # El broker necesita saber como relanzar Strata tras cada job GPU
                            # (2026-10-06: antes no existia y el restart petaba con
                            # 'llama-server executable not configured')
                            $env:OPENCLAW_STRATA_START_SCRIPT = $strataStartScript
                            $env:OPENCLAW_LLAMA_PARALLEL = "1"
                            $env:OPENCLAW_LLAMA_N_GPU_LAYERS = "99"
                            $env:OPENCLAW_LLAMA_BATCH_SIZE = "2048"
                            $env:OPENCLAW_LLAMA_PROFILE = $useModel
                            $env:OPENCLAW_LLAMA_UBATCH_SIZE = "1024"
                        }
                        else {
                            $env:OPENCLAW_USE_BACKEND = "llama-server"

                            $env:OPENCLAW_LLAMA_SLOT_SAVE_PATH = Join-Path $openclawRoot "slot-cache"
                            $env:OPENCLAW_BROKER_LOG_FILE = Join-Path $openclawRoot "broker.log"
                            if ($llamaServerExe) { $env:OPENCLAW_LLAMA_SERVER_EXE = $llamaServerExe }
                            if ($modelFile) { $env:OPENCLAW_LLAMA_MODEL = $modelFile }
                            if ($mmProjFile) { $env:OPENCLAW_LLAMA_MMPROJ = $mmProjFile }
                            if ($draftModelFile) { $env:OPENCLAW_LLAMA_DRAFT_MODEL = $draftModelFile }
                            if ($llamaLogFile) { $env:OPENCLAW_LLAMA_LOG_FILE = $llamaLogFile }
                            $env:OPENCLAW_LLAMA_PORT = [string]$llamaPort
                            $env:OPENCLAW_LLAMA_CTX_SIZE = $ctxSize
                            $env:OPENCLAW_LLAMA_PARALLEL = if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) { "1" } else { "2" }
                            $env:OPENCLAW_LLAMA_N_GPU_LAYERS = "99"
                            $env:OPENCLAW_LLAMA_BATCH_SIZE = "2048"
                            $env:OPENCLAW_LLAMA_PROFILE = $useModel
                            if ($useModel -in @("qwen38_27b_unsloth_q6k_mtp","qwen38_27b_unsloth_q6k_dflash2","qwen38_27b_nvfp4_q8attn_mtp")) {
                                $env:OPENCLAW_LLAMA_UBATCH_SIZE = "1024"
                                $env:OPENCLAW_LLAMA_CTX_CHECKPOINTS = "32"
                                $env:OPENCLAW_LLAMA_CHAT_TEMPLATE = ""
                            } else {
                                $env:OPENCLAW_LLAMA_UBATCH_SIZE = "512"
                            }
                        }

            $brokerLauncher = Join-Path $PSHOME "powershell.exe"
            if (-not (Test-Path $brokerLauncher)) { $brokerLauncher = "powershell.exe" }

            $brokerArgs = @(
                "-NoLogo",
                "-ExecutionPolicy", "Bypass",
                "-File", $brokerWindowScript,
                "-PythonExe", $brokerPython,
                "-BrokerScript", $brokerScript,
                "-Port", "$brokerPort",
                "-LogFile", $brokerLogFile
            )
            if ($useWTTabs) {
                wt.exe -w 0 new-tab --title "ComfyUI Broker :$brokerPort" -- $brokerLauncher $brokerArgs
                $brokerProcess = $null
                Write-Host "  Broker lanzado en pestana de Windows Terminal..." -ForegroundColor Gray
            } else {
                $brokerProcess = Start-Process $brokerLauncher -ArgumentList $brokerArgs -WindowStyle Normal -PassThru
                Write-Host "  Broker lanzado en ventana separada (PID: $($brokerProcess.Id))..." -ForegroundColor Gray
            }
            Write-Host "[OK] Broker de ComfyUI lanzado (puerto $brokerPort)" -ForegroundColor Green
        }
    }
}
else {
    if ($startBrokerOnBoot) { Write-Host "[!] comfyui-broker.py no encontrado" -ForegroundColor Yellow }
    else { Write-Host "[3/6] Broker ComfyUI: modo bajo demanda (no se arranca en boot)" -ForegroundColor DarkGray }
}
Write-Host ""

# 5. Arrancar Wyoming STT bridge
if ($useWhisper) {
    Write-Host "[4/6] Iniciando Wyoming STT Bridge (puerto 10300)..." -ForegroundColor Yellow
    $wyomingSttScript = Find-Script "wyoming-whisper-bridge.py"
    if ($wyomingSttScript) {
        $sttRunning = $false
        try {
            $sock = New-Object System.Net.Sockets.TcpClient
            $sock.Connect("127.0.0.1", 10300)
            $sock.Close()
            $sttRunning = $true
        } catch {}
        if ($sttRunning) {
            Write-Host "[OK] Wyoming STT Bridge ya esta corriendo" -ForegroundColor Green
        } else {
            $sttDir = Split-Path $wyomingSttScript
            $sttDriveLetter = $sttDir.Substring(0,1).ToLower()
            $wslSttDir = "/mnt/$sttDriveLetter" + ($sttDir.Substring(2) -replace '\\','/')
            $sttProc = Start-Process wsl.exe -ArgumentList "-d", "Ubuntu", "--", "python3", "$wslSttDir/wyoming-whisper-bridge.py", "--whisper-url", "http://host.docker.internal:8787", "--port", "10300" -WindowStyle Hidden -PassThru
            $wyomingSttPid = $sttProc.Id
            Write-Host "[OK] Wyoming STT Bridge lanzado (PID: $wyomingSttPid, puerto 10300)" -ForegroundColor Green
        }
    } else {
        Write-Host "[!] wyoming-whisper-bridge.py no encontrado" -ForegroundColor Yellow
    }
} else {
    Write-Host "[4/6] Wyoming STT Bridge desactivado (useWhisper=false)" -ForegroundColor DarkGray
}
Write-Host ""

# 6. Arrancar Wyoming TTS bridge
if ($useWhisper) {
    Write-Host "[5/6] Iniciando Wyoming TTS Bridge (puerto 10200)..." -ForegroundColor Yellow
    $wyomingTtsScript = Find-Script "wyoming-edge-tts-bridge.py"
    if ($wyomingTtsScript) {
        $ttsRunning = $false
        try {
            $sock = New-Object System.Net.Sockets.TcpClient
            $sock.Connect("127.0.0.1", 10200)
            $sock.Close()
            $ttsRunning = $true
        } catch {}
        if ($ttsRunning) {
            Write-Host "[OK] Wyoming TTS Bridge ya esta corriendo" -ForegroundColor Green
        } else {
            $ttsDir = Split-Path $wyomingTtsScript
            $ttsDriveLetter = $ttsDir.Substring(0,1).ToLower()
            $wslTtsDir = "/mnt/$ttsDriveLetter" + ($ttsDir.Substring(2) -replace '\\','/')
            $ttsProc = Start-Process wsl.exe -ArgumentList "-d", "Ubuntu", "--", "python3", "$wslTtsDir/wyoming-edge-tts-bridge.py", "--port", "10200" -WindowStyle Hidden -PassThru
            $wyomingTtsPid = $ttsProc.Id
            Write-Host "[OK] Wyoming TTS Bridge lanzado (PID: $wyomingTtsPid, puerto 10200)" -ForegroundColor Green
        }
    } else {
        Write-Host "[!] wyoming-edge-tts-bridge.py no encontrado" -ForegroundColor Yellow
    }
} else {
    Write-Host "[5/6] Wyoming TTS Bridge desactivado (useWhisper=false)" -ForegroundColor DarkGray
}
Write-Host ""

# 7. Arrancar Hermes WebUI (WSL, puerto 8787)
if ($useHermesWebUI) {
    Write-Host "Iniciando Hermes WebUI (puerto 8787)..." -ForegroundColor Yellow
    $hermesWebUIPort = 8787
    $hwuiRunning = $false
    try { $null = Invoke-RestMethod -Uri "http://localhost:${hermesWebUIPort}/health" -Method Get -TimeoutSec 2 -ErrorAction Stop; $hwuiRunning = $true } catch {}

    if ($hwuiRunning) {
        Write-Host "[OK] Hermes WebUI ya esta corriendo en puerto $hermesWebUIPort" -ForegroundColor Green
    } elseif ($useWTTabs) {
        $hwuiDir = "/mnt/" + $PSScriptRoot.Substring(0,1).ToLower() + ($PSScriptRoot.Substring(2) -replace '\\','/')
        $hwuiCmd = "cd '$hwuiDir' && HERMES_WEBUI_HOST=0.0.0.0 exec bash ./start-hermes-webui.sh"
        wt.exe -w 0 new-tab --title "Hermes WebUI :$hermesWebUIPort" -- wsl.exe -d Ubuntu -- bash -lc $hwuiCmd
        Write-Host "[OK] Hermes WebUI lanzado en pestana WSL (puerto $hermesWebUIPort)" -ForegroundColor Green
        Write-Host "  URL: http://localhost:$hermesWebUIPort" -ForegroundColor Gray
    } else {
        Write-Host "[!] Hermes WebUI requiere Windows Terminal para pestanas WSL" -ForegroundColor Yellow
    }

    # Port proxy para acceso LAN (la IP de WSL2 cambia en cada reinicio)
    $wslIp = (wsl.exe -d Ubuntu -- hostname -I).Trim().Split()[0]
    if ($wslIp) {
        Write-Host "  Configurando port proxy LAN (WSL2 IP: $wslIp)..." -ForegroundColor DarkCyan
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $netshSetup = @"
netsh interface portproxy delete v4tov4 listenport=$hermesWebUIPort listenaddress=0.0.0.0 2>`$null
netsh interface portproxy add v4tov4 listenport=$hermesWebUIPort listenaddress=0.0.0.0 connectport=$hermesWebUIPort connectaddress=$wslIp
`$fw = netsh advfirewall firewall show rule name="Hermes WebUI LAN" 2>`$null
if (`$fw -notmatch 'Hermes WebUI LAN') { netsh advfirewall firewall add rule name="Hermes WebUI LAN" dir=in action=allow protocol=tcp localport=$hermesWebUIPort }
"@
        if ($isAdmin) {
            Invoke-Expression $netshSetup
        } else {
            $tmpScript = Join-Path ([System.IO.Path]::GetTempPath()) "hermes-portproxy-setup.ps1"
            $netshSetup | Set-Content $tmpScript -Encoding UTF8
            Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$tmpScript`"" -WindowStyle Hidden -Wait
            try { Remove-Item $tmpScript -Force } catch {}
        }
        Write-Host "  [OK] Port proxy LAN activo ($hermesWebUIPort -> ${wslIp}:$hermesWebUIPort)" -ForegroundColor Green
    } else {
        Write-Host "  [!] No se pudo obtener la IP de WSL2, acceso LAN no disponible" -ForegroundColor Yellow
    }
} else {
    Write-Host "Hermes WebUI desactivado (useHermesWebUI=false)" -ForegroundColor DarkGray
}
Write-Host ""

# 8. Arrancar Open WebUI
$openWebuiProcess = $null
if ($useOpenWebUI) {
    Write-Host "[6/6] Iniciando Open WebUI (puerto 8080)..." -ForegroundColor Yellow
    $openWebuiExe = "E:\Workspace\open-webui\.venv\Scripts\open-webui.exe"
    $openWebuiPort = 8080

    if (-not (Test-Path $openWebuiExe)) {
        Write-Host "[!] No se encuentra open-webui.exe en $openWebuiExe" -ForegroundColor Red
    } else {
        $owuiRunning = $false
        try { $null = Invoke-RestMethod -Uri "http://localhost:${openWebuiPort}/health" -Method Get -TimeoutSec 2 -ErrorAction Stop; $owuiRunning = $true } catch {}

        if ($owuiRunning) {
            Write-Host "[OK] Open WebUI ya esta corriendo en puerto $openWebuiPort" -ForegroundColor Green
        } else {
            $owuiEnv = @{
                DATA_DIR                       = "E:\Workspace\open-webui\data"
                OPENAI_API_BASE_URL            = "http://localhost:8642/v1"
                OPENAI_API_KEY                 = "hermes-owui-a7f3c9e2b1d4"
                WEBUI_AUTH                     = "true"
                PORT                           = "$openWebuiPort"
                HF_HUB_OFFLINE                 = "1"
                HF_HUB_DISABLE_SYMLINKS_WARNING = "1"
                AUDIO_STT_ENGINE               = "openai"
                AUDIO_STT_OPENAI_API_BASE_URL  = "http://localhost:8787/v1"
                AUDIO_STT_OPENAI_API_KEY       = "not-needed"
                AUDIO_STT_MODEL                = "whisper-1"
            }
            if ($useWTTabs) {
                $owuiLaunchScript = Join-Path $openclawRoot "owui-launch.cmd"
                $owuiLines = @("@echo off")
                foreach ($kv in $owuiEnv.GetEnumerator()) { $owuiLines += "set $($kv.Key)=$($kv.Value)" }
                $owuiLines += "`"$openWebuiExe`" serve"
                $owuiLines | Set-Content $owuiLaunchScript -Encoding ASCII
                wt.exe -w 0 new-tab --title "Open WebUI :$openWebuiPort" -- cmd /c "`"$owuiLaunchScript`""
            } else {
                foreach ($kv in $owuiEnv.GetEnumerator()) { [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value, "Process") }
                $openWebuiProcess = Start-Process $openWebuiExe -ArgumentList "serve" -WindowStyle Minimized -PassThru
            }
            Write-Host "[OK] Open WebUI lanzado (puerto $openWebuiPort)" -ForegroundColor Green
            Write-Host "  URL: http://localhost:$openWebuiPort" -ForegroundColor Gray
        }
    }
    Write-Host ""
}

# Warm-up
if ($llamaNeedsWarmup) {
    if ($useModel -eq "qwen38_flashnext_nvfp4") {
        # 2026-10-14: no esperar a Strata (si falla al arrancar, el resto ya esta lanzado)
        Write-Host "  Strata carga en segundo plano (sin espera). Log: $strataLogFile" -ForegroundColor Gray
    }
    elseif ($useModel -eq "ignis_27b_nvfp4") {
        Write-Host "  ignis carga en segundo plano (sin espera). Log: $ignisLogFile" -ForegroundColor Gray
    }
    elseif ($false) {
        Write-Host "  Esperando a que Strata cargue el modelo..." -ForegroundColor Yellow
        $maxWait = 300
        $waited = 0
        $strataReady = $false
        while ($waited -lt $maxWait) {
            Start-Sleep -Seconds 5
            $waited += 5
            if ((Get-StrataState -Port $strataPort) -eq "loaded") {
                $strataReady = $true
                break
            }
            if ($waited % 30 -eq 0) {
                Write-Host "  Cargando modelo... ($waited s)" -ForegroundColor Gray
            }
        }
        if ($strataReady) {
            Write-Host "[OK] Strata listo (puerto $strataPort)" -ForegroundColor Green
        }
        else {
            Write-Host "[!] Strata puede seguir cargando; warm-up se hara con la primera peticion" -ForegroundColor Yellow
        }
    }
    else {
        Write-Host "  Esperando a que llama-server cargue el modelo..." -ForegroundColor Yellow
        $maxWait = 180
        $waited = 0
        $llamaReady = $false
        while ($waited -lt $maxWait) {
            Start-Sleep -Seconds 3
            $waited += 3
            try {
                $null = Invoke-RestMethod -Uri "http://localhost:${llamaPort}/health" -Method Get -TimeoutSec 3 -ErrorAction Stop
                $llamaReady = $true
                break
            } catch {}
            if ($waited % 15 -eq 0) {
                Write-Host "  Cargando modelo... ($waited s)" -ForegroundColor Gray
            }
        }
        if ($llamaReady) {
            Write-Host "[OK] llama-server listo (puerto $llamaPort)" -ForegroundColor Green
            Invoke-LlamaWarmup -Port $llamaPort
        }
        else {
            Write-Host "[!] llama-server puede seguir cargando; warm-up se hara con la primera peticion" -ForegroundColor Yellow
        }
    }
}

Write-Host ""
Write-Host "=========================================" -ForegroundColor Magenta
Write-Host "  Todos los servicios lanzados" -ForegroundColor Green
Write-Host "  Hermes gateway corriendo en pestana WSL" -ForegroundColor Gray
Write-Host "  Hermes Desktop backend: http://localhost:$hermesDesktopPort" -ForegroundColor Gray
if ($useModel -eq "qwen38_flashnext_nvfp4") {
    $summaryLabel8097 = if ($activeStrataProfile -eq "basalt-mxfp8") { "Basalt (Qwen4 MXFP8) API" } elseif ($activeStrataProfile -eq "basalt-mxfp8-uncensored") { "Basalt (Qwen4 MXFP8 uncensored) API" } elseif ($activeStrataProfile -eq "basalt-uncensored") { "Basalt (Qwen4 uncensored) API" } elseif ($activeStrataProfile -eq "basalt") { "Basalt (Qwen4) API" } elseif ($activeStrataProfile -eq "qwen4") { "Qwen4 (llama.cpp) API" } else { "Strata API" }
    Write-Host "  ${summaryLabel8097}: http://localhost:8097/v1  ($modelLabel)" -ForegroundColor Gray
    Write-Host "  API Key: ~/.hermes/secrets/strata-api-key" -ForegroundColor Gray
}
elseif ($useModel -eq "ignis_27b_nvfp4") {
    Write-Host "  ignis API: http://localhost:$ignisPort/v1  ($modelLabel)" -ForegroundColor Gray
    Write-Host "  API Key: ~/.hermes/secrets/strata-api-key" -ForegroundColor Gray
}
else {
    Write-Host "  llama-server: http://localhost:$llamaPort  ($modelLabel)" -ForegroundColor Gray
}
if ($useHermesWebUI) { Write-Host "  Hermes WebUI: https://localhost:8787" -ForegroundColor Gray }
if ($useOpenWebUI) { Write-Host "  Open WebUI: http://localhost:8080" -ForegroundColor Gray }
Write-Host "  Presiona Ctrl+C para detener todo" -ForegroundColor Gray
Write-Host "=========================================" -ForegroundColor Magenta
Write-Host ""

# Keep alive + cleanup
try {
    while ($true) { Start-Sleep -Seconds 60 }
}
finally {
    Write-Host ""
    if ($useModel -eq "qwen38_flashnext_nvfp4") {
        Write-Host "[cleanup] Strata sigue corriendo (puerto 8097). Para detenerlo: taskkill /F /IM strata.exe /IM strata-vision.exe" -ForegroundColor Gray
    }
    elseif ($useModel -eq "ignis_27b_nvfp4") {
        Write-Host "[cleanup] ignis sigue corriendo (puerto $ignisPort). Para detenerlo: taskkill /F /IM ignis-server.exe" -ForegroundColor Gray
    }
    else {
        Write-Host "[cleanup] llama-server sigue corriendo (puerto $llamaPort). Para detenerlo: Stop-Process -Name llama-server -Force" -ForegroundColor Gray
    }
    if ($brokerProcess -and -not $brokerProcess.HasExited) {
        Write-Host "[cleanup] Deteniendo broker ComfyUI (PID: $($brokerProcess.Id))..." -ForegroundColor Yellow
        Stop-Process -Id $brokerProcess.Id -Force -ErrorAction SilentlyContinue
        Write-Host "[OK] Broker ComfyUI detenido." -ForegroundColor Green
    }
    if ($whisperProcess -and -not $whisperProcess.HasExited) {
        Write-Host "[cleanup] Deteniendo servidor Whisper (PID: $($whisperProcess.Id))..." -ForegroundColor Yellow
        Stop-Process -Id $whisperProcess.Id -Force -ErrorAction SilentlyContinue
        Write-Host "[OK] Servidor Whisper detenido." -ForegroundColor Green
    }
    if ($wyomingSttPid) {
        Write-Host "[cleanup] Deteniendo Wyoming STT Bridge (PID: $wyomingSttPid)..." -ForegroundColor Yellow
        try { Stop-Process -Id $wyomingSttPid -Force -ErrorAction SilentlyContinue } catch {}
        wsl.exe -d Ubuntu -- pkill -f "wyoming-whisper-bridge.py" 2>$null
        Write-Host "[OK] Wyoming STT Bridge detenido." -ForegroundColor Green
    }
    if ($wyomingTtsPid) {
        Write-Host "[cleanup] Deteniendo Wyoming TTS Bridge (PID: $wyomingTtsPid)..." -ForegroundColor Yellow
        try { Stop-Process -Id $wyomingTtsPid -Force -ErrorAction SilentlyContinue } catch {}
        wsl.exe -d Ubuntu -- pkill -f "wyoming-edge-tts-bridge.py" 2>$null
        Write-Host "[OK] Wyoming TTS Bridge detenido." -ForegroundColor Green
    }
    if ($openWebuiProcess -and -not $openWebuiProcess.HasExited) {
        Write-Host "[cleanup] Deteniendo Open WebUI (PID: $($openWebuiProcess.Id))..." -ForegroundColor Yellow
        Stop-Process -Id $openWebuiProcess.Id -Force -ErrorAction SilentlyContinue
        Write-Host "[OK] Open WebUI detenido." -ForegroundColor Green
    }
    # Limpiar port proxy LAN
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) {
        $null = netsh interface portproxy delete v4tov4 listenport=8787 listenaddress=0.0.0.0 2>$null
    } else {
        Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -Command `"netsh interface portproxy delete v4tov4 listenport=8787 listenaddress=0.0.0.0`"" -WindowStyle Hidden -Wait
    }
    Write-Host "[cleanup] Port proxy LAN eliminado." -ForegroundColor Gray
    Write-Host "[OK] Todo limpio. Hasta luego!" -ForegroundColor Cyan
    Start-Sleep -Seconds 2
    [Environment]::Exit(0)
}
