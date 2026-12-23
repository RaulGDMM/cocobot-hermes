# basalt-nemo-fallback-check.ps1 - vigila la carga de Mistral 5 Nano (Basalt) en :8097.
# Exito (exit 0): /health loaded:true con modelo distinto de qwen4-35b, o 'weights  loaded' en lo que
#                 ESTE arranque ha escrito en serve.log -> crea basalt-nemo-ok.flag.
# Fallo (exit 1): 8 min sin cargar, o el proceso basalt* muere sin cargar -> mata nemo,
#                 revierte strata-profile.txt a basalt-mxfp8 y crea basalt-nemo-fail.flag
#                 (el router, al ver el flag, ya no reintenta nemo hasta que se borre a mano).
# Cocobot 23/12/2026: el broker puede parar Nano segundos despues de cargar (tandas seguidas de ComfyUI).
# /health solo responde mientras vive y el sondeo es cada 5 s: el 22/12 a las 18:58 lo dio por muerto y
# acabo en Qwen4. La linea del log sigue ahi aunque el motor ya no exista.
param(
    [string]$Dir = 'E:\Workspace\Openclaw\basalt-nemo',
    [string]$Prof = 'E:\Workspace\Openclaw\strata-nvfp4\strata-nvfp4\config\strata-profile.txt',
    [string]$HealthUrl = 'http://127.0.0.1:8097/health',
    [string]$ProcName = 'basalt',
    [int]$TimeoutSec = 480
)
$ErrorActionPreference = 'SilentlyContinue'
$okFlag = "$Dir\basalt-nemo-ok.flag"
$failFlag = "$Dir\basalt-nemo-fail.flag"
$serveLog = "$Dir\serve.log"
# tamano del log antes de que este arranque escriba: solo cuenta lo que venga despues
$logStart = 0
if (Test-Path $serveLog) { $logStart = (Get-Item $serveLog).Length }

function Test-WeightsLoaded {
    try {
        $fs = [IO.File]::Open($serveLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $off = $logStart
            if ($fs.Length -lt $off) { $off = 0 }   # log truncado o rotado
            $null = $fs.Seek($off, [IO.SeekOrigin]::Begin)
            $text = (New-Object IO.StreamReader($fs)).ReadToEnd()
        } finally { $fs.Dispose() }
    } catch { return $false }
    return ($text -match '\[server\] weights\s+loaded')
}

function Complete-Ok {
    Remove-Item $failFlag -Force
    # arranque correcto: el loop breaker solo debe contar fallos seguidos, asi que se reinicia el contador
    Remove-Item "$Dir\nemo-attempts.txt" -Force
    Set-Content -Path $okFlag -Value (Get-Date -Format o)
    exit 0
}

$deadline = (Get-Date).AddSeconds($TimeoutSec)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    # Si el router ya cambio de perfil (p. ej. timeout y arranque de qwen4), no debemos tocar procesos.
    # solo la linea 1 es el perfil; debajo puede haber comentarios '# ...' (strata-profile.sh / fallback-check los conservan)
    try { $currentProfile = ((Get-Content $Prof -TotalCount 1) -join '').Trim() } catch { $currentProfile = '' }
    if ($currentProfile -ne 'basalt-nemo') { exit 1 }
    try { $h = Invoke-RestMethod -Uri $HealthUrl -TimeoutSec 4 } catch { $h = $null }
    if ($h -and $h.loaded -eq $true -and $h.model -ne 'qwen4-35b') { Complete-Ok }
    if (Test-WeightsLoaded) { Complete-Ok }
    if (-not (Get-Process -Name "$ProcName*")) { break }   # el engine murio sin llegar a cargar
}
if (Test-WeightsLoaded) { Complete-Ok }   # escribio la linea justo antes de que lo parasen
Get-Process -Name "$ProcName*" | Stop-Process -Force
Set-Content -Path $Prof -Value 'basalt-mxfp8'
Set-Content -Path $failFlag -Value (Get-Date -Format o)
exit 1
