# One-time setup (run elevated): task 'Cocobot NVIDIA Enable' + desktop shortcut
# + run it once now. Logs to setup-nvidia-on.log next to this script.
$ErrorActionPreference = 'Stop'
$log = 'E:\Workspace\Hermes\scripts\setup-nvidia-on.log'
try {
    $taskName = 'Cocobot NVIDIA Enable'
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue

    $action    = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument '/c "E:\Workspace\Hermes\scripts\nvidia-on.cmd"'
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Description 'Reactiva el contenedor NVIDIA App + overlay y abre la app (modo juegos). Reversible con Start Hermes (Cocobot NVIDIA Quiet).' | Out-Null

    # Desktop shortcut (no UAC on click: the task itself is elevated)
    $desktop = [Environment]::GetFolderPath('Desktop')
    $lnkPath = Join-Path $desktop 'NVIDIA App ON.lnk'
    $ws = New-Object -ComObject WScript.Shell
    $sc = $ws.CreateShortcut($lnkPath)
    $sc.TargetPath = 'C:\Windows\System32\schtasks.exe'
    $sc.Arguments  = '/Run /TN "Cocobot NVIDIA Enable"'
    $sc.WorkingDirectory = 'C:\Windows\System32'
    $sc.Description = 'Reactiva servicios y overlay (Alt+Z) de la NVIDIA App para jugar'
    $sc.Windowstyle = 7
    $nvAppExe = 'C:\Program Files\NVIDIA Corporation\NVIDIA App\CEF\NVIDIA App.exe'
    if (Test-Path $nvAppExe) { $sc.IconLocation = "$nvAppExe, 0" }
    $sc.Save()

    # Run it right now
    Start-ScheduledTask -TaskName $taskName
    Start-Sleep -Seconds 10
    $svc = Get-Service NvContainerLocalSystem
    $ovl = @(Get-Process 'NVIDIA Overlay' -ErrorAction SilentlyContinue).Count
    $app = @(Get-Process 'NVIDIA App' -ErrorAction SilentlyContinue).Count
    @(
        "task registered: $taskName"
        "lnk: $lnkPath (exists: $(Test-Path $lnkPath))"
        "NvContainerLocalSystem: $($svc.Status) / $($svc.StartType)"
        "NVIDIA Overlay procs: $ovl | NVIDIA App procs: $app"
    ) | Set-Content $log -Encoding UTF8
} catch {
    "ERROR: $($_.Exception.Message)" | Set-Content $log -Encoding UTF8
    throw
}
