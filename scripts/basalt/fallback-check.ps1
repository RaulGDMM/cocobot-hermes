# Cocobot 2026-11-09: decide si una salida de Basalt debe devolver el perfil a normal.
# Solo si en ESTE arranque nunca llego a "weights  loaded" (fallo de arranque). Si ya servia y lo pararon
# (start-hermes.ps1, broker, cierre de ventana) el perfil se queda en basalt.
$sl = 'E:\Workspace\Openclaw\basalt\serve.log'
$mk = 'E:\Workspace\Openclaw\basalt\serve.log.start'
$pf = 'E:\Workspace\Openclaw\strata-nvfp4\strata-nvfp4\config\strata-profile.txt'
$loaded = $false
try {
  $start = [int64]((Get-Content $mk -TotalCount 1).Trim())
  $fs = [IO.File]::Open($sl, 'Open', 'Read', 'ReadWrite')
  try { $null = $fs.Seek($start, 'Begin'); $txt = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Close() }
  $loaded = $txt -match 'weights\s+loaded'
} catch { $loaded = $false }
if ($loaded) {
  Write-Host '[start-cocobot] basalt estaba cargado y se paro: el perfil se queda en basalt'
} else {
  $cur = ''
  try { $cur = ((Get-Content $pf -TotalCount 1) -join '').Trim() } catch {}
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
    $target = 'normal'
  }
  $lines = @(Get-Content $pf -ErrorAction SilentlyContinue | Select-Object -Skip 1)
  Set-Content -Path $pf -Value (@($target) + $lines) -Encoding ASCII
}
exit 0
