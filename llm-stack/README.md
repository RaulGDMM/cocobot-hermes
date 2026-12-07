# Stack LLM local — Basalt + Qwen4-35B-A3B (motor por defecto)

> **Estado verificado: 2026-12-04.** Este directorio contiene el script de arranque, la configuración viva y los scripts auxiliares del motor [Basalt](https://github.com/jesdga95/basalt), que sirve **Qwen4-35B-A3B NVFP4 + DFlash2** en el puerto `8097` con API compatible OpenAI. Los actualizadores de los tres motores del stack están en [`../scripts/`](../scripts/).
>
> English version: [README.en.md](README.en.md)

---

## Qué es esto

El stack de inferencia local de Cocobot: en vez de APIs en la nube, un motor local sirve el modelo en `:8097`. Configuración actual (verificada el 04/12/2026):

| Componente | Detalle |
|---|---|
| **Motor** | Basalt (fork de Strata para Blackwell sm_120), compilado de `main` post-v0.6.2 (incluye el fix KV `4dbca9ce`, 04/12/2026) |
| **Modelo** | Qwen4-35B-A3B en pack NVFP4 (`.basalt` v2, ~42-46 GB) + drafter **DFlash2** inyectado (754 MiB) |
| **Contexto** | 512K tokens (`max-context: 524288`), KV `int8` |
| **API** | OpenAI-compatible en `0.0.0.0:8097`, alias del modelo `qwen4-35b`, autenticación por Bearer key |

**Rendimiento medido** (RTX 5090 32 GB + 64 GB RAM + 7800X3D; A/B emparejado lossless 512K vs llama.cpp 256K, 04/12/2026):

- Decode: **342-522 t/s** (llama.cpp: 85-211 t/s → Basalt gana 2,0-4,7×)
- Prefill: **16,5-18,6K t/s** (llama.cpp: 4,2-6,6K → ~2,8-3,4×)
- Long-context: **7/7 agujas hasta 392K**
- Visión GPU: **0,38 s** por imagen (CPU: 1,42 s)
- Pico VRAM a 510K + visión: **30,1 / 32,6 GiB** (2,5 GiB libres)

## Arquitectura

```
Windows                                            WSL (Ubuntu)
┌───────────────────────────────────────┐   ┌──────────────────────────┐
│ basalt.exe serve :8097 (GPU)          │◄──│ Hermes Agent             │
│   ^ perfil: config\strata-profile.txt │   │   provider custom:strata │
│   basalt | qwen4 | normal | uncensored│   └──────────────────────────┘
│ start-cocobot.cmd (router de perfiles)│   ┌──────────────────────────┐
│   fallback: strata-nvfp4 (fork        │◄──│ ComfyUI broker :8791     │
│   sergqwer) y llama.cpp (perfil qwen4)│   │   (GPU bajo demanda)     │
└───────────────────────────────────────┘   └──────────────────────────┘
```

**Un motor a la vez**: todos pelean por la misma VRAM y la RAM page-locked. El broker de ComfyUI (`:8791`) orquesta los relevos (para el motor, ejecuta el trabajo GPU y relanza vía `start-cocobot.cmd`). Nunca lances dos motores en paralelo.

## Perfiles

La primera línea de `config\strata-profile.txt` (en la instalación de strata-nvfp4) elige el motor en cada arranque. `start-cocobot.cmd` la lee:

| Perfil | Motor | Modelo | Rol |
|---|---|---|---|
| `basalt` **(activo)** | Basalt (main) | Qwen4-35B-A3B NVFP4 + DFlash2, 512K ctx | Default |
| `qwen4` | llama.cpp (build b12980) | Qwen4-35B-A3B UD-Q4_K_XL GGUF, 256K ctx | Alternativa A/B (pierde: 85-211 t/s) |
| `normal` | Strata fork (sergqwer) | Qwen3.8-Flash-Next NVFP4-GPTQ, 262K ctx | Fallback de arranque (low-RAM + disk tier) |
| `uncensored` | Strata fork | Ídem `normal` + control vector uncensor | Opt-in |

Si Basalt nunca llega a `weights loaded` en su log, `fallback-check.ps1` revierte el perfil a `normal` en el arranque siguiente (mismo patrón en `qwen4-fallback-check.ps1` para llama.cpp). `volver-a-normal.cmd` revierte a mano. Para conmutar `normal`↔`uncensored` en el fork Strata, ver la skill `strata-profile-switch` de este repo.

## Requisitos previos

**Hardware (configuración probada):**

- NVIDIA **RTX 5090 32 GB** (Blackwell sm_120). Los kernels de velocidad de Basalt apuntan a sm_120; en RTX 40 la ruta FP4 degrada a 8-bit y el rendimiento se aproxima al de Strata (dato de comunidad: «un par de t/s de diferencia»).
- **64 GB RAM** (DDR5-6000 probado). `set-budget.ps1` acota el presupuesto residente a [24, 39] GiB según RAM libre. Con menos RAM: baja `max-context` y los caches de conversación. Con más: amplía los topes en `set-budget.ps1` y sube `conversation-cache-mib`.
- ~120 GB de disco libres (pack ~46 GB + conversation-disk 16 GiB + backups).

**Software:**

- Windows 10/11 con driver NVIDIA **R580+**
- **CUDA 13 runtime** (cudart/cuBLAS) en el PATH — necesario para el archive de releases; para compilar de fuente, CUDA Toolkit 13.x completo (`nvcc`)
- **Python 3.12** — la capa serve de Basalt se lanza con `basalt.exe serve --python <ruta>`
- **WSL2 + Ubuntu** con `git` y `python3` — solo si usas Hermes Agent o el actualizador de Basalt por compilación (invoca `wsl -e git` / `wsl -e python3`)
- `curl.exe` y PowerShell 5+ (los actualizadores los usan)
- Para compilar llama.cpp de fuente: Visual Studio Build Tools (C++), CMake y Ninja
- [Hermes Agent](https://github.com/NousResearch/hermes-agent) (opcional, como frontend de agente)

## Instalación

### 1. Basalt

Dos vías (las implementa `../scripts/actualizar-basalt.bat`):

- **A) Archive de release** (~1 min): descarga el `-windows-x64.zip` de [releases](https://github.com/jesdga95/basalt/releases) y vuelca `bin\`, `serve\`, `tools\`, `data\` sobre la instalación (traen binario + capa serve; NO traen libs CUDA ni `.venv`).
- **B) Compilar de fuente** (~5 min): clona `main` y ejecuta `win-tools\build.bat`.

> ⚠️ **Gate obligatorio para packs Qwen4**: el soporte de Qwen4-35B-A3B está en `main` **después de v0.6.2** (fix KV `4dbca9ce`, 04/12/2026; release 0.7.0 aún sin publicar). Los builds anteriores a ese fix **corrompen el KV** con peticiones de distinto largo en tándem (loops `!!!!` a temp=0, needle 4-5/12). **NO cargues packs Qwen4 en releases < 0.7.0**: usa la vía B (main).

### 2. Pack del modelo (NVFP4 + DFlash2)

1. **Pack principal** — descarga de Hugging Face (elige una opción), colócala en `<basalt>\models\Qwen4-35B-A3B-NVFP4.basalt` (formato `.basalt` v2, ~42-46 GB):
   - **[kaushikvira/Qwen4-35B-A3B-NVFP4](https://huggingface.co/kaushikvira)** — 1ª opción: NVFP4 con escalas calibradas de RadixArk (KLD 0,0196 / top-1 95,69%); benchiado en 5090 32 GB con el fix KV: decode 372,8 t/s, needle 12/12, VRAM 21-24 GiB. Incluye mmproj, MTP y el `.prof` de arranque en frío.
   - **Pack oficial jesdga** — retador: KLD 0,0230; DFlash2 por defecto en una tarjeta (structured 1027 t/s); requiere ≥ 0.7.0/main.
   - (Plaguekind, origen FP8 oficial: sin KLD/bench público — descartado de momento.)
2. **Drafter DFlash2** — descarga [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk) (754 MiB) e inyectalo en el pack:

   ```bat
   python tools\convert\convert.py --drafter <dir-dflash2> --into models\Qwen4-35B-A3B-NVFP4.basalt --undo-dir models\dflash2-undo
   ```

   Reversible bit a bit con `--roll-back` (el undo-dir conserva `header.bin`/`meta.bin`).
3. **Perfil de expertos en frío**: `models\qwen4exp-40x256.prof` (viene con el pack kaushikvira). La config lo referencia por ruta absoluta en `engine.expert-profile`.

> **Tip de descarga (verificado 04/12)**: el CDN de Hugging Face capa **por IP**, no por conexión (48 conexiones ≈ mismo agregado que 1; single-conn 0,3-1,7 MB/s desde WSL por la sobrecarga NAT). Camino rápido: **Windows nativo** (`C:\Windows\System32\curl.exe`) con método chunked/rango + resume y `sha256` final (~13 MB/s single-conn; `hashlib.file_digest` hashea 42 GiB en ~23 s). `HF_XET_HIGH_PERFORMANCE` y `HF_HUB_ENABLE_HF_TRANSFER` no ayudan; `hf-mirror.com` arranca bien pero sufre slow-drips.

### 3. Configuración

Copia [`basalt_config.json`](basalt_config.json) (la config viva, comentada abajo) a `<basalt>\basalt_config.json`. Formato v2 — `serve/config.py` **solo admite 4 claves raíz**: `version`, `server`, `engine`, `models`.

Puntos clave:

- El **muestreo va dentro de la entry de `models`** (`temperature`, `top-p`, `top-k`, `reasoning-effort`, `reasoning-budget-tokens`, `thinking-loop-tokens`, `max-running`, `vision`). NO copies el bloque `"sampling"` del `config.json` de HF: da `unexpected key 'sampling'`.
- `kv: "int8"` (k8v4/q4_0/nvfp4 serializan slots), `max-context: 524288`, `resident-experts: true`, `spec: 8`, `prefill: "auto"`.
- `expert-profile`: **ruta absoluta** al `.prof`.
- **Ajuste a 64 GB RAM**: los configs de ejemplo del pack vienen de cajas mayores — aquí `conversation-cache-mib` está bajado (65536→8192), `conversation-cache-slots` 16, `max-running` 2, y el `resident-budget-gib` lo reescribe `set-budget.ps1` en cada arranque.
- **Omitir `relaxed-drafting`**: en A/B añadió neologismos/CJK y verbosidad en español con T=1.0; sin él ya se miden 342-522 t/s.
- **Nunca actives `--parallel` / `slot-full-context`**: regla de un solo usuario. Parten el contexto en slots y multiplican el KV, robando RAM de expertos → el motor rehúsa arrancar (`resident-budget-gib too high`). Las mejoras atadas a multi-slot NO aplican a esta caja.
- El fichero de config tiene finales de línea **mixtos LF/CRLF**: edítalo a nivel de bytes con Python, no con plantillas.

### 4. Arranque

Ubicación de los ficheros de este directorio en la máquina destino:

| Fichero | Destino |
|---|---|
| `start-cocobot.cmd` | `<strata-nvfp4>\strata-nvfp4\` (router; lo lanzan `start-hermes.ps1` y el broker) |
| `basalt_config.json`, `set-budget.ps1`, `fallback-check.ps1` | `<basalt>\` |
| `qwen4-fallback-check.ps1` | `<models>\qwen4-35b-a3b\` |
| `volver-a-normal.cmd`, `ver-log-basalt.bat` | Escritorio (accesos directos) |

Cadena de arranque (`Start Hermes` → `start-hermes.ps1`, o relevo del broker) → `start-cocobot.cmd` lee `config\strata-profile.txt`:

- **`basalt`** → ejecuta `set-budget.ps1` (reescribe `resident-budget-gib` = RAM libre − 9 GiB, acotado [24, 39]; nunca falla el arranque: ante error deja el config como estaba y marca `serve.log.start`) → lanza `bin\basalt.exe serve --config <basalt_config.json> --api-key *** --python <python312>` en `:8097`.
- **Salida con error** → `fallback-check.ps1`: si Basalt nunca llegó a `weights loaded` en ESTE arranque, revierte el perfil a `normal` (arranca el fork Strata en el siguiente intento). Si ya servía y lo pararon, el perfil se queda.

**API key** (esta copia del repo está saneada — no lleva key inline): `start-cocobot.cmd` la lee en este orden: (1) variable de entorno `STRATA_API_KEY`, (2) `%USERPROFILE%\.hermes\secrets\strata-api-key`, (3) `config\api-key.txt`. Crea una con, p. ej., `openssl rand -hex 24` (o PowerShell: `-join ((48..57)+(97..122) | Get-Random -Count 32 | % {[char]$_})`). La copia viva del PC mantiene la key inline (fuente de verdad histórica).

**Arranque manual mínimo** (sin el fallback Strata, solo para probar Basalt):

```bat
set PATH=<basalt>\win-tools\ninja;%PATH%
<basalt>\bin\basalt.exe serve --config <basalt>\basalt_config.json --api-key *** --python <python312>\python.exe
```

### 5. Verificación

```bash
curl http://127.0.0.1:8097/health
```

Respuesta esperada (04/12/2026):

```json
{"status": "ok", "max_context": 524288, "model": "qwen4-35b", "images": true,
 "api_key": true, "loaded": true, "loading": false, "service": "basalt"}
```

- `/health` NO requiere auth; los endpoints `/v1/*` sí (Bearer key).
- Log del servidor: `<basalt>\serve.log` (marca de inicio: `serve.log.start`); log interno del motor: `C:\Users\<usuario>\.cache\basalt\<id>\engine.log`. Accesos directos: `ver-log-basalt.bat` (tail en vivo).
- Sonda de decode: 3 tiradas a `/v1/chat/completions` (la 1ª fría lee ~35% lenta); referencia corta en cálido: 342-522 t/s.
- Desde WSL, el motor se alcanza por la IP NAT de Windows (no `127.0.0.1`): `ip route | grep default` → p. ej. `http://172.23.176.1:8097`.
- El `/health` del broker (`:8791`) tarda ~4 s (consulta procesos/GPU): usa `--max-time 15` si lo sondeas.

### 6. Integración con Hermes Agent (opcional)

Provider `custom:strata` en la config de Hermes: `base_url: http://127.0.0.1:8097/v1` (o la IP NAT si el agente vive en WSL), modelo `qwen4-35b`, API key del fichero de secretos de arriba. El muestreo lo marca la model card del pack (thinking 1.0/0.95/20); `reasoning_effort` de Hermes viaja en la petición y la plantilla lo mapea a sentences de sistema.

## Actualizadores (`../scripts/`)

Tres `.bat` con menú, backup previo y restauración automática si algo falla. Todos aceptan automatización sin preguntas:

- `HERMES_UPDATER_CHOICE=1|2|3` — elige opción sin menú (camino para agentes)
- `HERMES_UPDATER_NO_PAUSE=1` — sin pausa final
- `HERMES_UPDATER_FORCE=1` — (solo basalt) anula el auto-cancel de «misma versión»

**Común a los tres:**

- Se niegan a tocar nada con el motor en ejecución (`basalt.exe` / `strata.exe` / `llama-server.exe`); el de Strata los detiene antes del backup.
- El de Strata **protege `config\` y `start-cocobot.cmd`**: los excluye del despliegue y los guarda/reponga tal cual (un update los pisó una vez, 15/10/2026).
- **Mantén los `.bat`/`.cmd` con finales CRLF**: con LF se rompen los `goto`/labels («etiqueta no encontrada»).
- **Ajusta las variables de directorio** al principio de cada script (`BASALT_DIR`, `STRATA_DIR`, `LLAMA_DIR`, `BACKUP_BASE`, …) a tu máquina.
- Probar menús interactivos desde WSL no funciona (`set /p` no admite stdin rediruido): usa `HERMES_UPDATER_CHOICE`.

### `actualizar-basalt.bat` — motor Basalt

| Opción | Qué hace |
|---|---|
| [1] Archive | Descarga el último `-windows-x64.zip`, respalda `bin\` en `backup-bin\`, vuelca `bin/serve/tools/data` con robocopy /MIR, escribe marker `basalt-release.txt`. **NO toca `basalt_config.json` ni `models\`** |
| [2] Compilar | `git fetch --depth 1` + `reset --hard origin/main` + `win-tools\build.bat`; guarda el SHA anterior en `basalt-previous-sha.txt` (rollback: `git reset --hard <sha>`) |
| [3] Restaurar | Devuelve `bin\` desde `backup-bin\` |

Requisitos: [2] necesita WSL+git y `win-tools\ninja`; el archive necesita driver R580+ y CUDA 13 runtime (cudart/cuBLAS) en PATH. El menú consulta GitHub al abrir y compara con la versión instalada (marker o `CMakeLists.txt`).

⚠️ Con pack Qwen4: no retrocedas a un archive/release anterior al fix KV (ver gate en Instalación). Tras actualizar, lee la sección **Upgrading** de la release: flags quitados/renombrados y deps nuevas de `requirements.txt` (instálalas en el intérprete que usa el serve). Contrastar claims de velocidad con sus condiciones antes de aplicarlos.

### `actualizar-strata-nvfp4.bat` — fork sergqwer/strata-nvfp4 (perfiles `normal`/`uncensored`)

| Opción | Qué hace |
|---|---|
| [1] Release | Descarga el bundle `strata-nvfp4-*-windows-x64.zip` (~400 MB) **con verificación SHA-256** contra el digest de la release, despliega sobre la instalación conservando `.venv-serve\`, `pack\`, `models\`, `config\` y `start-cocobot.cmd`; reaplica el parche local `--use-temp-file` a `tools\nvfp4_convert.py`; actualiza deps de `.venv-serve`; verifica con `strata.exe` (ayuda) y `engine\BUILD.json` |
| [2] Restaurar | Menú de backups `strata-nvfp4-backup-<fecha>\` (config\ y start-cocobot.cmd NO se restauran desde backup) |

**Por qué el fork y no Strata upstream**: el fork trae el **low-RAM mode** (`--low-ram`/`--ram-budget`, page-lock en slices — en 64 GB Windows el `--mmap-experts` de upstream llenaba la RAM), el **disk tier de conversaciones** (`--conversation-disk-*`, PR upstream #1937 sin fusionar) y RAM release under pressure. Se rebasea sobre cada release upstream, así que quedarse en el fork no pierde novedades; ir a upstream perdería low-RAM + disk tier.

Requisitos: instalación del fork (`engine\strata.exe`), `curl.exe`, PowerShell.

### `actualizar-llama-cpp.bat` — llama.cpp (perfil `qwen4` y setup GGUF clásico)

| Opción | Qué hace |
|---|---|
| [1] Release oficial | Detecta dinámicamente el asset CUDA 13.x más alto (`llama-*-bin-win-cuda-13.*-x64.zip` + `cudart-*`), instala en `LLAMA_DIR`, verifica `llama-server.exe --version` |
| [2] Compilar master | Clona/actualiza `llama.cpp-src`, CMake+Ninja con `-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=120` (Blackwell) y `-DGGML_CUDA_FA_ALL_QUANTS=ON` |
| [3] Restaurar | Menú de backups `llama-cpp-backup-<fecha>\` |

Restaura los **wrappers de vídeo** (`ffmpeg.exe`/`ffprobe.exe` + `*_real.exe`, anti-deadlock upstream #24429) desde el backup tras instalar; si un wrapper se pierde, aborta y restaura solo (no se cierra en silencio como «éxito»).

Requisitos: [1] solo descarga; [2] necesita git, CMake, Ninja, `nvcc` (CUDA Toolkit 13.1) y Visual Studio Build Tools con C++ (`vcvars64.bat` se localiza con `vswhere`).

## Troubleshooting y pitfalls conocidos

- **Loops `!!!!` / needle fallido con pack Qwen4** → build anterior al fix KV `4dbca9ce`. Recompila de `main` (vía B). No cargues Qwen4 en releases < 0.7.0.
- **El motor rehúsa arrancar (`resident-budget-gib too high`)** → knobs multi-slot activados o budget fuera de banda. Un solo usuario: sin `--parallel`; deja el budget a `set-budget.ps1`.
- **Basalt no arranca** → mira `serve.log` después de la marca `serve.log.start`. Si nunca llegó a `weights loaded`, el perfil revierte solo a `normal` (Strata). Tras una racha de fallos, **reinicia Windows** en vez de reintentar (el estado de memoria page-locked se degrada).
- **Descargas de HF lentas/estancadas** → capa por IP del CDN. Windows nativo + curl chunked con resume (ver tip en Instalación).
- **Vídeo en Basalt** → solo lee vídeo desde v0.3.3 y necesita las DLLs compartidas de FFmpeg 8 junto a `basalt.exe` (el cwd no se busca). Fuente: releases `BtbN/FFmpeg-Builds` (`ffmpeg-n8.1-latest-win64-gpl-shared-8.1.zip` → `*/bin/*.dll` a `<basalt>\bin\`). Verifica en serve.log: `video on, FFmpeg 8`.
- **La config volvió sola tras un update** → el actualizador de Strata protege `config\`; el de Basalt no toca `basalt_config.json`. Compara con los `.bak-*` y restaura si procede.
- **Cambiar de perfil invalida diálogos aparcados** → el conv-disk refusea KV de otro modelo/engine/settings (`refused (another model, engine version or settings)`); el primer turno paga re-read completo. Es comportamiento correcto, no un bug.
- **Desde WSL, `cmd.exe` pelado no está en PATH** → invoca `/mnt/c/Windows/System32/cmd.exe /c "..."` con rutas Windows completas.
- **PowerShell vía interop desde WSL** → los StatusCode llegan con CR (`200\r`): `tr -d '\r'` antes de comparar. Para comandos con comillas/`$`, usa `-EncodedCommand` base64 UTF-16.
- **Dos motores a la vez** → nunca: VRAM + RAM page-locked en conflicto. Los relevos van por el broker `:8791` (`/v1/gpu-exec`, `async:true`) o parada manual.

## Historial y decisiones (breve)

- **04/12/2026 — Basalt + Qwen4-35B-A3B NVFP4 + DFlash2 como default.** A/B emparejado lossless (512K kv int8 vs llama.cpp 256K): Basalt gana 2,0-4,7× decode, ~2,8-3,4× prefill, 7/7 long-context hasta 392K, visión GPU 0,38 s, pico VRAM 30,1 GiB. DFlash2 inyectado con `convert.py --drafter` (reversible).
- **Perfil `qwen4`** (llama.cpp UD-Q4_K_XL, build b12980, visión on): queda como alternativa A/B y fallback — útil si Basalt falla o para benchmarks de paridad.
- **Perfiles `normal`/`uncensored`** (fork Strata + Qwen3.8-Flash-Next NVFP4-GPTQ): default anterior; fallback de arranque gracias al low-RAM mode y al disk tier que upstream no tiene.
- **Antecedentes**: la caja corrió densos 27B (Qwen3.6/3.8-27B) hasta oct-2026, luego Qwen3.8-Flash-Next vía fork Strata (NVFP4-GPTQ + DFlash2/MTP) hasta dic-2026. Ver skill `strata-nvfp4-tuning` del perfil Hermes para el ledger completo de rendimiento.

## Mapa de ficheros

```
llm-stack/
├── README.md / README.en.md    ← esta guía (ES / EN)
├── start-cocobot.cmd           ← router de motores por perfil (copia saneada, key via env/secrets)
├── basalt_config.json          ← config viva v2 (Qwen4-35B-A3B NVFP4 + DFlash2, 512K, kv int8)
├── set-budget.ps1              ← presupuesto residente dinámico en cada arranque
├── fallback-check.ps1          ← Basalt nunca cargó → perfil a normal
├── qwen4-fallback-check.ps1    ← llama.cpp (qwen4) nunca cargó → perfil a normal
├── volver-a-normal.cmd         ← reversión manual a normal
└── ver-log-basalt.bat          ← tail en vivo de serve.log
../scripts/
├── actualizar-basalt.bat       ← actualizador Basalt (archive / compilar / restaurar)
├── actualizar-strata-nvfp4.bat ← actualizador fork sergqwer (SHA-256, protege config\)
└── actualizar-llama-cpp.bat    ← actualizador llama.cpp (release CUDA 13.x / master / restaurar)
```
