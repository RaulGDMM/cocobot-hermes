@echo off
rem Callado de la suite ASUS (la invoca la tarea elevada 'Cocobot ASUS Quiet',
rem lanzada por start-hermes.ps1). Ventilacion: por BIOS (confirmado Raul).
rem NO toca AsusFanControlService/AsSysCtrlService/ROGLive/asComSvc (servicios
rem sin UI que no renacen apps). Reversible con asus-restore.cmd.
sc config ArmouryCrateService start= demand
sc stop ArmouryCrateService
schtasks /Change /TN "\ASUS\ArmourySocketServer" /DISABLE >nul 2>nul
schtasks /Change /TN "\ASUS\AcPowerNotification" /DISABLE >nul 2>nul
schtasks /Change /TN "\ASUS\NoiseCancelingEngine" /DISABLE >nul 2>nul
schtasks /Change /TN "\ASUS\ASUS AISuiteIII" /DISABLE >nul 2>nul
schtasks /Change /TN "\ASUS\ASUS DIPAwayMode" /DISABLE >nul 2>nul
schtasks /Change /TN "\ASUS\GpuFanHelper" /DISABLE >nul 2>nul
schtasks /Change /TN "\ASUS\P508PowerAgent_sdk" /DISABLE >nul 2>nul
taskkill /F /T /IM ArmouryCrate.exe >nul 2>nul
taskkill /F /T /IM ArmouryCrate.UserSessionHelper.exe >nul 2>nul
taskkill /F /T /IM asus_framework.exe >nul 2>nul
taskkill /F /T /IM ArmourySocketServer.exe >nul 2>nul
taskkill /F /T /IM ArmourySwAgent.exe >nul 2>nul
taskkill /F /T /IM asusns.exe >nul 2>nul
taskkill /F /T /IM AcPowerNotification.exe >nul 2>nul
taskkill /F /T /IM NoiseCancelingEngine.exe >nul 2>nul
taskkill /F /T /IM DipAwayMode.exe >nul 2>nul
taskkill /F /T /IM GpuFanHelper.exe >nul 2>nul
taskkill /F /T /IM CPUMetricsServer.exe >nul 2>nul
taskkill /F /T /IM SoundKeeper64.exe >nul 2>nul
exit 0
