@echo off
start "Basalt log (live)" powershell.exe -NoProfile -Command "Get-Content -Path 'E:\Workspace\Openclaw\basalt\serve.log' -Wait -Tail 30"
