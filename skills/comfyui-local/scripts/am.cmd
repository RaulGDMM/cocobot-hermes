@echo off
rem ACE Music wrapper para gpu-exec del broker.
rem Fix 2026-12-13: venv movido a ruta ASCII (C:\acemusic-venv) porque el
rem usuario Windows "Raul" (con acento) rompe la carga de xgrammar_bindings.dll
rem en tvm-ffi (DSOLibrary::Load usa encoding estrecho; issues
rem ThePie88/vLLM-ROCm-Windows#3 y SystemPanic/vllm-windows#87).
rem TMP/TEMP + caches de compilacion (triton/inductor/XDG) a ASCII: la ruta
rem del perfil con "á" también rompia el autotuning de torch-inductor/triton
rem (2026-12-13, 2nd incidente tras xgrammar: byte 0xfa = ú latin-1 en ruta).
if not exist C:\acmtmp mkdir C:\acmtmp
set TMP=C:\acmtmp
set TEMP=C:\acmtmp
set TRITON_CACHE_DIR=C:\acmtmp\triton
set TRITON_HOME=C:\acmtmp\triton_home
set TORCHINDUCTOR_CACHE_DIR=C:\acmtmp\inductor
set XDG_CACHE_HOME=C:\acmtmp\xc
set ACEMUSIC_PYTHON=C:\acemusic-venv\Scripts\python.exe
"C:\Program Files\ACE Music\acemusic.exe" %*
