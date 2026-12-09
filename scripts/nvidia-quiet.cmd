@echo off
rem Callado de NVIDIA: deja el contenedor LocalSystem en Manual, lo para y
rem mata contenedores/overlay de sesion. El servicio NO es el driver de video
rem (ese es NVDisplay.Container, intocado). Lo invoca start-hermes.ps1 via la
rem tarea 'Cocobot NVIDIA Quiet' (elevada) porque parar servicios exige admin.
sc config NvContainerLocalSystem start= demand
sc stop NvContainerLocalSystem
taskkill /F /IM nvcontainer.exe /FI "SESSIONID ne 0" >nul 2>nul
taskkill /F /IM "NVIDIA Overlay.exe" >nul 2>nul
taskkill /F /IM "NVIDIA App.exe" >nul 2>nul
exit 0
