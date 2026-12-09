@echo off
rem Reactiva el modo NVIDIA App (servicio auto+arrancado, self-update activo).
rem Lo invoca la tarea elevada "Cocobot NVIDIA Enable" via nvidia-play.cmd
rem (acceso directo escritorio). La GUI la abre nvidia-play.cmd NO elevada
rem (la NVIDIA App es Electron y con token elevado no arranca).
call "%~dp0nvidia-enable.cmd"
exit 0
