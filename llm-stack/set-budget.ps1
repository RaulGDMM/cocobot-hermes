# Cocobot 2026-11-09: resident-budget-gib dinamico al arrancar Basalt.
# budget = RAM libre - 7 GiB (suelo que exige Basalt) - 2 GiB (margen de crecimiento del resto), acotado a [24,39].
# Nunca falla el arranque: ante cualquier error deja el config como estaba.
# 2026-12-05 (Cocobot): param -ConfigFile para el perfil basalt-uncensored (default = config censurada).
param([string]$ConfigFile = 'E:\Workspace\Openclaw\basalt\basalt_config.json')
$ErrorActionPreference = 'Stop'
$cfg = $ConfigFile
$log = 'E:\Workspace\Openclaw\basalt\set-budget.log'
try {
  $os = Get-CimInstance Win32_OperatingSystem
  $freeGiB = $os.FreePhysicalMemory / 1MB
  $budget = [math]::Floor($freeGiB - 7 - 2)
  if ($budget -gt 39) { $budget = 39 }
  if ($budget -lt 24) { $budget = 24 }
  $txt = [IO.File]::ReadAllText($cfg)
  $new = [regex]::Replace($txt, '"resident-budget-gib"\s*:\s*[0-9.]+', ('"resident-budget-gib": ' + $budget))
  if ($new -ne $txt) { [IO.File]::WriteAllText($cfg, $new, (New-Object Text.UTF8Encoding $false)) }
  $msg = '{0} libre={1:N1}GiB -> resident-budget-gib={2}' -f (Get-Date -Format s), $freeGiB, $budget
} catch {
  $msg = '{0} ERROR {1} (config sin tocar)' -f (Get-Date -Format s), $_.Exception.Message
}
# marca de inicio para fallback-check.ps1: tamano actual de serve.log
try { $sl='E:\Workspace\Openclaw\basalt\serve.log'; $sz= if (Test-Path $sl) { (Get-Item $sl).Length } else { 0 }; Set-Content -Path 'E:\Workspace\Openclaw\basalt\serve.log.start' -Value $sz -Encoding ASCII } catch {}
Write-Host "[set-budget] $msg"
Add-Content -Path $log -Value $msg
exit 0
