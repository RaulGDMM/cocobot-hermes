@echo off
rem Mata Zotac FireStorm desde contexto elevado (la app corre elevada por el OC
rem y taskkill sin admin da Acceso denegado). El OC queda aplicado en el driver.
rem Lo invoca start-hermes.ps1 via la tarea 'Cocobot Stop FireStorm'.
taskkill /F /T /IM FireStorm.exe >nul 2>nul
exit 0
