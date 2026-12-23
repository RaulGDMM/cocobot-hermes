# 🥥 Cocobot-Hermes

**English** · [Español](README.es.md)

One-click startup for [Hermes Agent](https://github.com/NousResearch/hermes-agent) on Windows + WSL2, backed by a local LLM served on `:8097` (OpenAI-compatible API).

This is a personal setup tuned for an **RTX 5090 (32 GB VRAM) with 64 GB of RAM**. Some paths are hardcoded to `E:\Workspace`, so adapt them before reusing it.

## Requirements

- Windows 10/11 with [WSL2](https://learn.microsoft.com/en-us/windows/wsl/install) and a distribution named `Ubuntu`
- Windows Terminal
- Hermes Agent installed in WSL
- An NVIDIA GPU
- Python 3.12 on Windows, for the media broker and Whisper
- Engines and model weights, which are **not** in this repo:

```
Workspace/
├── Hermes/                          this repo
└── Openclaw/                        engines and models
    ├── basalt/                      Basalt engine + Qwen4 MXFP8 pack
    ├── basalt-nemo/                 Mistral 5 Nano pack and config
    ├── strata-nvfp4/strata-nvfp4/   Strata engine + start-cocobot.cmd (profile router)
    ├── llama.cpp-src/               llama.cpp build used by Muse
    └── models/muse-glimmer-1.5-nvfp4/
```

## Installation

1. Install Hermes in WSL:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash
   ```
2. Run `hermes setup` and add a custom provider **named `strata`** pointing to `http://<windows-host-ip>:8097/v1` (get the IP with `ip route show default | awk '{print $3}'`).
3. Install the engines you need under `Openclaw/`: [Basalt](https://github.com/jesdga95/basalt), [strata-nvfp4](https://github.com/sergqwer/strata-nvfp4), [llama.cpp](https://github.com/ggml-org/llama.cpp).
4. Optional: put `TELEGRAM_BOT_TOKEN` and other keys in `~/.hermes/.env` (`.env.example` is a reference).

## Usage

Double-click `start-hermes.bat`, or from PowerShell:

```powershell
.\start-hermes.ps1                                # engine + gateway
.\start-hermes.ps1 -LlamaOnly                     # engine only
.\start-hermes.ps1 -StrataProfile basalt-mxfp8    # set the profile, then start
```

> [!WARNING]
> To free VRAM and RAM, the startup script **closes Wallpaper Engine, Steam, the NVIDIA App, Nextcloud, the FireStorm tray and the ASUS suite**. Comment out the `Stop-*` calls in `start-hermes.ps1` if you don't want that.

On each start, `start-hermes-wsl.sh` syncs the provider, model name, context length and engine API key into the Hermes configuration to match the active profile.

## Model profiles

The active profile is the first line of `Openclaw/strata-nvfp4/strata-nvfp4/config/strata-profile.txt`.

| Profile | Model | Engine | Hermes context | If it cannot start |
|---|---|---|---|---|
| `basalt-nemo` | Mistral 5 Nano 95B-A7B | Basalt | 512K | `basalt-mxfp8` |
| `basalt-mxfp8` | Qwen4-35B-A3B MXFP8 | Basalt | 1M | `normal` |
| `basalt-mxfp8-uncensored` | Qwen4-35B-A3B MXFP8 + refusal vector | Basalt | 512K | censored variant if the vector is missing, `normal` if engine or pack is missing |
| `normal` | Qwen3.8 Flash-Next NVFP4 | Strata | 256K | none (base profile) |
| `uncensored` | Qwen3.8 Flash-Next NVFP4 + control vector | Strata | 256K | none |
| `muse` | Muse Glimmer 1.5 30B NVFP4 | llama.cpp | not synced | `basalt-mxfp8` |

An unknown profile name falls back to `normal`.

Known limits:

- `-StrataProfile` is only applied when the script already runs inside Windows Terminal; otherwise it relaunches itself without it.
- `muse` is handled by the router, the broker and the switch script only. `-StrataProfile` does not accept it and the launchers do not set its model name or context in Hermes.
- `start-hermes.ps1` checks that the Flash-Next files exist before starting the engine, **even for Basalt profiles**.
- After a failed `basalt-nemo` load, delete `Openclaw/basalt-nemo/basalt-nemo-fail.flag` to retry.

To switch profiles while everything is running, from WSL:

```bash
bash skills/strata-profile-switch/scripts/switch-and-watch.sh <profile>
```

## What gets started

| Service | Port | Default |
|---|---|---|
| LLM engine (Windows Terminal tab) | 8097 | on |
| Hermes gateway in WSL: Telegram, cron, Desktop webapp | 9120 | on |
| ComfyUI broker | 8791 | on demand |
| Whisper STT and Wyoming STT/TTS bridges | 8787, 10300, 10200 | off (`$useWhisper`) |
| Hermes WebUI | 8787 | off (`$useHermesWebUI`) |
| Open WebUI | 8080 | off (`$useOpenWebUI`) |

If Tailscale is installed, the gateway webapp is also published inside your tailnet.

## Image, video and music

The broker is not started at boot. It is launched through a Windows scheduled task, run with highest privileges, that executes `scripts/restart-comfyui-broker.ps1`:

```powershell
schtasks /Run /TN "Cocobot ComfyUI Broker"
```

For each GPU job the broker stops the LLM, runs ComfyUI and restores the engine with the active profile. The client scripts are in `skills/comfyui-local/`.

## Updating the engines

- [`scripts/actualizar-basalt.bat`](scripts/actualizar-basalt.bat)
- [`scripts/actualizar-strata-nvfp4.bat`](scripts/actualizar-strata-nvfp4.bat)
- [`scripts/actualizar-llama-cpp.bat`](scripts/actualizar-llama-cpp.bat)

## Repository map

| Path | Contents |
|---|---|
| `start-hermes.bat`, `start-hermes.ps1` | Launcher and Windows orchestrator |
| `start-hermes-wsl.sh` | Gateway startup and configuration sync |
| `start-hermes-desktop-backend.sh`, `start-hermes-chat.sh` | Optional dashboard and chat tab, not launched by default |
| `create-llama-only-shortcut.ps1` | Desktop shortcut for engine-only mode |
| `scripts/` | Broker, Whisper and Wyoming services, updaters, Windows helpers, git account switching |
| `scripts/basalt/` | Copies of the Basalt configs and watchdogs; the live ones are in `Openclaw/` |
| `skills/` | Backup of Hermes Agent skills |
| `catalog-parts/`, `dlss-pipeline/`, `hyperframes-promo/`, `estudios/`, `Performance/` | Side projects |
| `config/hermes.yaml`, `ver-metricas-llama.ps1` | Legacy files from the previous setup |

## Credits

[Hermes Agent](https://github.com/NousResearch/hermes-agent) by [Nous Research](https://nousresearch.com/), [Basalt](https://github.com/jesdga95/basalt), [strata-nvfp4](https://github.com/sergqwer/strata-nvfp4), [llama.cpp](https://github.com/ggml-org/llama.cpp) and ComfyUI. [OpenClaw](https://github.com/steipete/openclaw) was the original setup and is now retired here.

## License

MIT
