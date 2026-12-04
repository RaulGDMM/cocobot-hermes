# Cocobot 2026-12-04: tras morir llama-server (perfil qwen4), SOLO revertir el perfil a
# "normal" si el modelo NO llego a cargar. Si ya estaba cargado, la muerte fue una parada
# operativa (p.ej. Stop-Process del broker para ComfyUI) -> se mantiene qwen4.
# Espejo del patron basalt\fallback-check.ps1.
$ErrorActionPreference = 'SilentlyContinue'
$dir = 'E:\Workspace\Openclaw\models\qwen4-35b-a3b'
$log = Join-Path $dir 'llama-server.log'
$offFile = Join-Path $dir '.q4-load-offset'
$off = 0
if (Test-Path $offFile) { $off = [int](Get-Content $offFile -First 1) }
$loaded = $false
if (Test-Path $log) {
  $i = 0
  foreach ($l in (Get-Content $log)) {
    $i++
    if ($i -gt $off -and $l -match 'model loaded|listening on') { $loaded = $true; break }
  }
}
$pf = 'E:\Workspace\Openclaw\strata-nvfp4\strata-nvfp4\config\strata-profile.txt'
if (-not $loaded) {
  $rest = @()
  if (Test-Path $pf) { $rest = @(Get-Content $pf | Where-Object { $_ -match '^#' }) }
  (@('normal') + $rest) | Set-Content -Path $pf -Encoding ascii
  Write-Host '[qwen4-fallback] modelo no cargo -> perfil revertido a normal'
} else {
  Write-Host '[qwen4-fallback] modelo habia cargado -> se mantiene el perfil qwen4'
}
