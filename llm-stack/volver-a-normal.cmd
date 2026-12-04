@echo off
rem Vuelve al perfil anterior (NVFP4-GPTQ normal). Doble clic con todo cerrado.
setlocal
set "BASE=E:\Workspace\Openclaw\strata-nvfp4"
> "%BASE%\strata-nvfp4\config\strata-profile.txt" echo normal
echo  Perfil revertido a "normal" (NVFP4-GPTQ). Arranca start-hermes como siempre.
pause
