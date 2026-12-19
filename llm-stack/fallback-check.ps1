# Cocobot 2026-11-09: decide si una salida de Basalt debe devolver el perfil a otra variante.
# Cocobot 2026-12-15 (endurecido tras Basalt 0.8.0: faltaba uv.lock, `basalt serve` murio en el preflight y este
# script degrado basalt-mxfp8 a basalt EN SILENCIO). Ahora, solo si en ESTE arranque nunca llego a "weights  loaded":
#  - Si el arranque murio en el PREFLIGHT (lineas `basalt serve: error` / `basalt doctor: error`): es un problema de la
#    maquina o de los ficheros (Python, uv.lock, driver, cuBLAS, config, modelo, puerto), NO del perfil. Bajar de variante no lo
#    arregla y solo pierde tu perfil por defecto -> el perfil NO se toca y el diagnostico queda en start-failure.txt.
#  - Si el log no se puede leer: no se sabe que paso -> el perfil NO se toca.
#  - Cualquier otro fallo (el motor arranco y murio antes de cargar): cadena de fallback de siempre, pero con rastro:
#    comentario `# fallback-check ...` en strata-profile.txt y start-failure.txt (como volver: switch-and-watch.sh <perfil>).
# Si ya servia y lo pararon (start-hermes.ps1, broker, cierre de ventana) el perfil se queda y se borra start-failure.txt.
$sl = 'E:\Workspace\Openclaw\basalt\serve.log'
$mk = 'E:\Workspace\Openclaw\basalt\serve.log.start'
$pf = 'E:\Workspace\Openclaw\strata-nvfp4\strata-nvfp4\config\strata-profile.txt'
$nf = 'E:\Workspace\Openclaw\basalt\start-failure.txt'
$when = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$readOk = $false
$txt = ''
try {
  $start = [int64]((Get-Content $mk -TotalCount 1).Trim())
  $fs = [IO.File]::Open($sl, 'Open', 'Read', 'ReadWrite')
  try { $null = $fs.Seek($start, 'Begin'); $txt = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Close() }
  $readOk = $true
} catch { $readOk = $false }
$loaded = $readOk -and ($txt -match 'weights\s+loaded')
$cur = ''
try { $cur = ((Get-Content $pf -TotalCount 1) -join '').Trim() } catch {}

# lineas utiles del log de ESTE arranque (sin la decoracion de error de PowerShell), para el parte de fallo
function Get-FailureLines {
  $out = @()
  foreach ($l in ($txt -split "`r?`n")) {
    $t = $l.TrimEnd()
    if ($t.Trim() -eq '') { continue }
    if ($t -match '^\s*\+ ' -or $t -match 'CategoryInfo|FullyQualifiedErrorId' -or $t -match '^En l') { continue }
    $out += $t
  }
  if ($out.Count -gt 14) { $out = $out[($out.Count - 14)..($out.Count - 1)] }
  return $out
}
function Write-FailureNote($action) {
  try {
    $body = @("[$when] basalt no llego a cargar. Perfil al fallar: $cur", "Accion de fallback-check: $action", '--- ultimas lineas de serve.log de este arranque ---') + @(Get-FailureLines)
    Set-Content -Path $nf -Value $body -Encoding UTF8
  } catch {}
}

if ($loaded) {
  Write-Host '[start-cocobot] basalt estaba cargado y se paro: el perfil se queda en basalt'
  Remove-Item $nf -ErrorAction SilentlyContinue
} elseif (-not $readOk) {
  Write-Host "[start-cocobot] basalt fallo al arrancar y no se pudo leer serve.log: el perfil NO se toca (se queda en $cur)"
  Write-FailureNote 'perfil sin cambios (serve.log ilegible)'
} elseif ($txt -match 'basalt (serve|doctor): error') {
  Write-Host "[start-cocobot] basalt NO arranco: el preflight (doctor) detecto un problema de maquina o ficheros, no del perfil. El perfil NO se toca (se queda en $cur). Detalle: $nf"
  Write-FailureNote 'perfil sin cambios (fallo de preflight/doctor: bajar de variante no lo arregla)'
} else {
  $target = 'normal'
  if ($cur -eq 'basalt-mxfp8') {
    Write-Host '[start-cocobot] basalt mxfp8 calidad fallo al arrancar: perfil a basalt censurado NVFP4'
    $target = 'basalt'
  } elseif ($cur -eq 'basalt-mxfp8-uncensored') {
    Write-Host '[start-cocobot] basalt mxfp8 uncensored fallo al arrancar: perfil a basalt-uncensored'
    $target = 'basalt-uncensored'
  } elseif ($cur -eq 'basalt-uncensored') {
    Write-Host '[start-cocobot] basalt uncensored fallo al arrancar: perfil a basalt censurado'
    $target = 'basalt'
  } else {
    Write-Host '[start-cocobot] basalt fallo al arrancar: perfil a normal'
  }
  $lines = @(Get-Content $pf -ErrorAction SilentlyContinue | Select-Object -Skip 1 | Where-Object { $_ -notmatch '^# fallback-check' })
  $mark = "# fallback-check ${when}: $cur -> $target (arranque fallido, ver start-failure.txt; volver: switch-and-watch.sh $cur)"
  Set-Content -Path $pf -Value (@($target) + $lines + @($mark)) -Encoding ASCII
  Write-FailureNote "perfil $cur -> $target"
}
exit 0
