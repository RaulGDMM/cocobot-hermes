@echo off
rem Reactivacion completa del modo NVIDIA App (la invoca nvidia-app.cmd elevada):
rem servicio contenedor a Automatic + arrancado, y self-update otra vez activo.
sc config NvContainerLocalSystem start= auto
sc start NvContainerLocalSystem
schtasks /Change /TN "NVIDIA App SelfUpdate_{B2FE1952-0186-46C3-BAEC-A80AA35AC5B8}" /ENABLE
exit 0
