# 🥥 Cocobot-Hermes

[English](README.md) · **Español**

Arranque en un clic de [Hermes Agent](https://github.com/NousResearch/hermes-agent) en Windows + WSL2, con un LLM local servido en `:8097` (API compatible con OpenAI).

Es un montaje personal ajustado a una **RTX 5090 (32 GB de VRAM) con 64 GB de RAM**. Algunas rutas están fijas en `E:\Workspace`; adáptalas antes de reutilizarlo.

## Requisitos

- Windows 10/11 con [WSL2](https://learn.microsoft.com/es-es/windows/wsl/install) y una distribución llamada `Ubuntu`
- Windows Terminal
- Hermes Agent instalado en WSL
- Una GPU NVIDIA
- Python 3.12 en Windows, para el broker multimedia y Whisper
- Motores y pesos de los modelos, que **no** están en este repo:

```
Workspace/
├── Hermes/                          este repo
└── Openclaw/                        motores y modelos
    ├── basalt/                      motor Basalt + pack Qwen4 MXFP8
    ├── basalt-nemo/                 pack y configuración de Mistral 5 Nano
    ├── strata-nvfp4/strata-nvfp4/   motor Strata + start-cocobot.cmd (router de perfiles)
    ├── llama.cpp-src/               compilación de llama.cpp que usa Muse
    └── models/muse-glimmer-1.5-nvfp4/
```

## Instalación

1. Instala Hermes en WSL:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash
   ```
2. Ejecuta `hermes setup` y añade un proveedor personalizado **llamado `strata`** que apunte a `http://<ip-del-host-windows>:8097/v1` (la IP sale con `ip route show default | awk '{print $3}'`).
3. Instala los motores que necesites en `Openclaw/`: [Basalt](https://github.com/jesdga95/basalt), [strata-nvfp4](https://github.com/sergqwer/strata-nvfp4), [llama.cpp](https://github.com/ggml-org/llama.cpp).
4. Opcional: pon `TELEGRAM_BOT_TOKEN` y otras claves en `~/.hermes/.env` (`.env.example` sirve de referencia).

## Uso

Haz doble clic en `start-hermes.bat`, o desde PowerShell:

```powershell
.\start-hermes.ps1                                # motor + gateway
.\start-hermes.ps1 -LlamaOnly                     # solo el motor
.\start-hermes.ps1 -StrataProfile basalt-mxfp8    # fija el perfil y arranca
```

> [!WARNING]
> Para liberar VRAM y RAM, el script de arranque **cierra Wallpaper Engine, Steam, la NVIDIA App, Nextcloud, la bandeja de FireStorm y la suite de ASUS**. Si no lo quieres, comenta las llamadas `Stop-*` de `start-hermes.ps1`.

En cada arranque, `start-hermes-wsl.sh` sincroniza en la configuración de Hermes el proveedor, el nombre del modelo, el contexto y la clave del motor según el perfil activo.

## Perfiles de modelo

El perfil activo es la primera línea de `Openclaw/strata-nvfp4/strata-nvfp4/config/strata-profile.txt`.

| Perfil | Modelo | Motor | Contexto en Hermes | Si no puede arrancar |
|---|---|---|---|---|
| `basalt-nemo` | Mistral 5 Nano 95B-A7B | Basalt | 512K | `basalt-mxfp8` |
| `basalt-mxfp8` | Qwen4-35B-A3B MXFP8 | Basalt | 1M | `normal` |
| `basalt-mxfp8-uncensored` | Qwen4-35B-A3B MXFP8 + vector de rechazo | Basalt | 512K | variante censurada si falta el vector; `normal` si falta el motor o el pack |
| `normal` | Qwen3.8 Flash-Next NVFP4 | Strata | 256K | ninguno (perfil base) |
| `uncensored` | Qwen3.8 Flash-Next NVFP4 + vector de control | Strata | 256K | ninguno |
| `muse` | Muse Glimmer 1.5 30B NVFP4 | llama.cpp | sin sincronizar | `basalt-mxfp8` |

Un nombre de perfil desconocido cae en `normal`.

Limitaciones conocidas:

- `-StrataProfile` solo se aplica si el script ya se ejecuta dentro de Windows Terminal; si no, se relanza sin él.
- `muse` solo lo manejan el router, el broker y el script de cambio de perfil. `-StrataProfile` no lo admite y los lanzadores no ponen en Hermes su nombre ni su contexto.
- `start-hermes.ps1` comprueba que existan los ficheros de Flash-Next antes de arrancar el motor, **incluso con perfiles de Basalt**.
- Si `basalt-nemo` no llega a cargar, borra `Openclaw/basalt-nemo/basalt-nemo-fail.flag` para reintentarlo.

Para cambiar de perfil con todo en marcha, desde WSL:

```bash
bash skills/strata-profile-switch/scripts/switch-and-watch.sh <perfil>
```

## Qué se arranca

| Servicio | Puerto | Por defecto |
|---|---|---|
| Motor LLM (pestaña de Windows Terminal) | 8097 | activado |
| Gateway de Hermes en WSL: Telegram, cron, webapp de Desktop | 9120 | activado |
| Broker de ComfyUI | 8791 | bajo demanda |
| Whisper STT y puentes Wyoming STT/TTS | 8787, 10300, 10200 | desactivado (`$useWhisper`) |
| Hermes WebUI | 8787 | desactivado (`$useHermesWebUI`) |
| Open WebUI | 8080 | desactivado (`$useOpenWebUI`) |

Si Tailscale está instalado, la webapp del gateway también se publica dentro de tu tailnet.

## Imagen, vídeo y música

El broker no arranca con el sistema. Se lanza con una tarea programada de Windows, con privilegios elevados, que ejecuta `scripts/restart-comfyui-broker.ps1`:

```powershell
schtasks /Run /TN "Cocobot ComfyUI Broker"
```

En cada trabajo de GPU, el broker para el LLM, ejecuta ComfyUI y restaura el motor con el perfil activo. Los scripts cliente están en `skills/comfyui-local/`.

## Actualizar los motores

- [`scripts/actualizar-basalt.bat`](scripts/actualizar-basalt.bat)
- [`scripts/actualizar-strata-nvfp4.bat`](scripts/actualizar-strata-nvfp4.bat)
- [`scripts/actualizar-llama-cpp.bat`](scripts/actualizar-llama-cpp.bat)

## Mapa del repositorio

| Ruta | Contenido |
|---|---|
| `start-hermes.bat`, `start-hermes.ps1` | Lanzador y orquestador en Windows |
| `start-hermes-wsl.sh` | Arranque del gateway y sincronización de la configuración |
| `start-hermes-desktop-backend.sh`, `start-hermes-chat.sh` | Dashboard y pestaña de chat opcionales; no se lanzan por defecto |
| `create-llama-only-shortcut.ps1` | Acceso directo del escritorio para arrancar solo el motor |
| `scripts/` | Broker, servicios Whisper y Wyoming, actualizadores, utilidades de Windows, cambio de cuenta de git |
| `scripts/basalt/` | Copias de las configuraciones y vigilantes de Basalt; los vivos están en `Openclaw/` |
| `skills/` | Copia de seguridad de skills de Hermes Agent |
| `catalog-parts/`, `dlss-pipeline/`, `hyperframes-promo/`, `estudios/`, `Performance/` | Proyectos paralelos |
| `config/hermes.yaml`, `ver-metricas-llama.ps1` | Ficheros heredados del montaje anterior |

## Créditos

[Hermes Agent](https://github.com/NousResearch/hermes-agent) de [Nous Research](https://nousresearch.com/), [Basalt](https://github.com/jesdga95/basalt), [strata-nvfp4](https://github.com/sergqwer/strata-nvfp4), [llama.cpp](https://github.com/ggml-org/llama.cpp) y ComfyUI. [OpenClaw](https://github.com/steipete/openclaw) fue el montaje original y aquí está retirado.

## Licencia

MIT
