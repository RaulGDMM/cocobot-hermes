# Local LLM Stack — Basalt + Qwen4-35B-A3B (default engine)

> **State verified: 2026-12-04.** This directory holds the startup script, the live configuration and the helper scripts for the [Basalt](https://github.com/jesdga95/basalt) engine, which serves **Qwen4-35B-A3B NVFP4 + DFlash2** on port `8097` with an OpenAI-compatible API. The updaters for the three engines of the stack live in [`../scripts/`](../scripts/).
>
> Spanish version: [README.md](README.md)

---

## What this is

Cocobot's local inference stack: instead of cloud APIs, a local engine serves the model on `:8097`. Current configuration (verified 2026-12-04):

| Component | Detail |
|---|---|
| **Engine** | Basalt (Strata fork for Blackwell sm_120), built from `main` post-v0.6.2 (includes the KV fix `4dbca9ce`, 2026-12-04) |
| **Model** | Qwen4-35B-A3B in an NVFP4 pack (`.basalt` v2, ~42-46 GB) + injected **DFlash2** drafter (754 MiB) |
| **Context** | 512K tokens (`max-context: 524288`), KV `int8` |
| **API** | OpenAI-compatible on `0.0.0.0:8097`, model alias `qwen4-35b`, Bearer-key auth |

**Measured performance** (RTX 5090 32 GB + 64 GB RAM + 7800X3D; paired lossless A/B 512K vs llama.cpp 256K, 2026-12-04):

- Decode: **342-522 t/s** (llama.cpp: 85-211 t/s → Basalt wins 2.0-4.7×)
- Prefill: **16.5-18.6K t/s** (llama.cpp: 4.2-6.6K → ~2.8-3.4×)
- Long-context: **7/7 needles up to 392K**
- GPU vision: **0.38 s** per image (CPU: 1.42 s)
- VRAM peak at 510K + vision: **30.1 / 32.6 GiB** (2.5 GiB free)

## Architecture

```
Windows                                            WSL (Ubuntu)
┌───────────────────────────────────────┐   ┌──────────────────────────┐
│ basalt.exe serve :8097 (GPU)          │◄──│ Hermes Agent             │
│   ^ profile: config\strata-profile.txt │   │   provider custom:strata │
│   basalt | qwen4 | normal | uncensored│   └──────────────────────────┘
│ start-cocobot.cmd (profile router)    │   ┌──────────────────────────┐
│   fallback: strata-nvfp4 (sergqwer    │◄──│ ComfyUI broker :8791     │
│   fork) and llama.cpp (qwen4 profile) │   │   (GPU on demand)        │
└───────────────────────────────────────┘   └──────────────────────────┘
```

**One engine at a time**: they all fight for the same VRAM and page-locked RAM. The ComfyUI broker (`:8791`) orchestrates the handovers (stops the engine, runs the GPU job, relaunches via `start-cocobot.cmd`). Never run two engines in parallel.

## Profiles

The first line of `config\strata-profile.txt` (in the strata-nvfp4 installation) picks the engine on every boot. `start-cocobot.cmd` reads it:

| Profile | Engine | Model | Role |
|---|---|---|---|
| `basalt` **(active)** | Basalt (main) | Qwen4-35B-A3B NVFP4 + DFlash2, 512K ctx | Default |
| `qwen4` | llama.cpp (build b12980) | Qwen4-35B-A3B UD-Q4_K_XL GGUF, 256K ctx | A/B alternative (loses: 85-211 t/s) |
| `normal` | Strata fork (sergqwer) | Qwen3.8-Flash-Next NVFP4-GPTQ, 262K ctx | Boot fallback (low-RAM + disk tier) |
| `uncensored` | Strata fork | Same as `normal` + uncensor control vector | Opt-in |

If Basalt never reaches `weights loaded` in its log, `fallback-check.ps1` reverts the profile to `normal` on the next boot (same pattern in `qwen4-fallback-check.ps1` for llama.cpp). `volver-a-normal.cmd` reverts manually. For switching `normal`↔`uncensored` on the Strata fork, see the `strata-profile-switch` skill in this repo.

## Prerequisites

**Hardware (tested configuration):**

- NVIDIA **RTX 5090 32 GB** (Blackwell sm_120). Basalt's speed kernels target sm_120; on RTX 40 the FP4 path degrades to 8-bit and performance approaches Strata (community data point: «a couple of t/s of difference»).
- **64 GB RAM** (DDR5-6000 tested). `set-budget.ps1` clamps the resident budget to [24, 39] GiB based on free RAM. With less RAM: lower `max-context` and the conversation caches. With more: widen the clamps in `set-budget.ps1` and raise `conversation-cache-mib`.
- ~120 GB free disk (pack ~46 GB + conversation-disk 16 GiB + backups).

**Software:**

- Windows 10/11 with NVIDIA driver **R580+**
- **CUDA 13 runtime** (cudart/cuBLAS) on PATH — required for release archives; to build from source you need the full CUDA Toolkit 13.x (`nvcc`)
- **Python 3.12** — Basalt's serve layer is launched with `basalt.exe serve --python <path>`
- **WSL2 + Ubuntu** with `git` and `python3` — only if you use Hermes Agent or the compile-path Basalt updater (it invokes `wsl -e git` / `wsl -e python3`)
- `curl.exe` and PowerShell 5+ (the updaters use them)
- To build llama.cpp from source: Visual Studio Build Tools (C++), CMake and Ninja
- [Hermes Agent](https://github.com/NousResearch/hermes-agent) (optional, as the agent frontend)

## Installation

### 1. Basalt

Two paths (both implemented by `../scripts/actualizar-basalt.bat`):

- **A) Release archive** (~1 min): download the `-windows-x64.zip` from [releases](https://github.com/jesdga95/basalt/releases) and merge `bin\`, `serve\`, `tools\`, `data\` over the installation (they bring the binary + serve layer; NOT CUDA libs or `.venv`).
- **B) Build from source** (~5 min): clone `main` and run `win-tools\build.bat`.

> ⚠️ **Mandatory gate for Qwen4 packs**: Qwen4-35B-A3B support is on `main` **after v0.6.2** (KV fix `4dbca9ce`, 2026-12-04; release 0.7.0 not published yet). Builds before that fix **corrupt the KV** on tandem requests of differing lengths (`!!!!` loops at temp=0, needle 4-5/12). **DO NOT load Qwen4 packs on releases < 0.7.0**: use path B (main).

### 2. Model pack (NVFP4 + DFlash2)

1. **Main pack** — download from Hugging Face (pick one), place at `<basalt>\models\Qwen4-35B-A3B-NVFP4.basalt` (`.basalt` v2 format, ~42-46 GB):
   - **[kaushikvira/Qwen4-35B-A3B-NVFP4](https://huggingface.co/kaushikvira)** — first choice: NVFP4 with RadixArk-calibrated scales (KLD 0.0196 / top-1 95.69%); benchmarked on a 5090 32 GB with the KV fix: decode 372.8 t/s, needle 12/12, VRAM 21-24 GiB. Includes mmproj, MTP and the cold-boot `.prof`.
   - **Official jesdga pack** — challenger: KLD 0.0230; DFlash2 by default on a single card (structured 1027 t/s); requires ≥ 0.7.0/main.
   - (Plaguekind, official FP8 origin: no public KLD/bench — discarded for now.)
2. **DFlash2 drafter** — download [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk) (754 MiB) and inject it into the pack:

   ```bat
   python tools\convert\convert.py --drafter <dflash2-dir> --into models\Qwen4-35B-A3B-NVFP4.basalt --undo-dir models\dflash2-undo
   ```

   Bit-exact reversible with `--roll-back` (the undo dir keeps `header.bin`/`meta.bin`).
3. **Cold-boot expert profile**: `models\qwen4exp-40x256.prof` (ships with the kaushikvira pack). The config references it by absolute path in `engine.expert-profile`.

> **Download tip (verified 2026-12-04)**: Hugging Face's CDN throttles **per IP**, not per connection (48 connections ≈ same aggregate as 1; single-conn 0.3-1.7 MB/s from WSL due to NAT overhead). Fast path: **native Windows** (`C:\Windows\System32\curl.exe`) with a chunked/range method + resume and a final `sha256` (~13 MB/s single-conn; `hashlib.file_digest` hashes 42 GiB in ~23 s). `HF_XET_HIGH_PERFORMANCE` and `HF_HUB_ENABLE_HF_TRANSFER` don't help; `hf-mirror.com` starts fine but suffers slow-drips.

### 3. Configuration

Copy [`basalt_config.json`](basalt_config.json) (the live config, commented below) to `<basalt>\basalt_config.json`. Format v2 — `serve/config.py` **only accepts 4 root keys**: `version`, `server`, `engine`, `models`.

Key points:

- **Sampling goes inside the `models` entry** (`temperature`, `top-p`, `top-k`, `reasoning-effort`, `reasoning-budget-tokens`, `thinking-loop-tokens`, `max-running`, `vision`). Do NOT copy the `"sampling"` block from the HF `config.json`: it errors with `unexpected key 'sampling'`.
- `kv: "int8"` (k8v4/q4_0/nvfp4 serialize slots), `max-context: 524288`, `resident-experts: true`, `spec: 8`, `prefill: "auto"`.
- `expert-profile`: **absolute path** to the `.prof`.
- **64 GB RAM tuning**: the pack's example configs come from bigger machines — here `conversation-cache-mib` is lowered (65536→8192), `conversation-cache-slots` 16, `max-running` 2, and `set-budget.ps1` rewrites `resident-budget-gib` on every boot.
- **Omit `relaxed-drafting`**: in A/B it added neologisms/CJK and verbosity in Spanish at T=1.0; without it you already measure 342-522 t/s.
- **Never enable `--parallel` / `slot-full-context`**: single-user rule. They split the context into slots and multiply the KV, stealing expert RAM → the engine refuses to boot (`resident-budget-gib too high`). Multi-slot-tied improvements do NOT apply to this box.
- The config file has **mixed LF/CRLF line endings**: edit it byte-level with Python, not with templates.

### 4. Startup

Where the files of this directory go on the target machine:

| File | Destination |
|---|---|
| `start-cocobot.cmd` | `<strata-nvfp4>\strata-nvfp4\` (router; launched by `start-hermes.ps1` and the broker) |
| `basalt_config.json`, `set-budget.ps1`, `fallback-check.ps1` | `<basalt>\` |
| `qwen4-fallback-check.ps1` | `<models>\qwen4-35b-a3b\` |
| `volver-a-normal.cmd`, `ver-log-basalt.bat` | Desktop (shortcuts) |

Boot chain (`Start Hermes` → `start-hermes.ps1`, or broker handover) → `start-cocobot.cmd` reads `config\strata-profile.txt`:

- **`basalt`** → runs `set-budget.ps1` (rewrites `resident-budget-gib` = free RAM − 9 GiB, clamped to [24, 39]; never fails the boot: on error it leaves the config untouched and marks `serve.log.start`) → launches `bin\basalt.exe serve --config <basalt_config.json> --api-key *** --python <python312>` on `:8097`.
- **Exit with error** → `fallback-check.ps1`: if Basalt never reached `weights loaded` in THIS boot, it reverts the profile to `normal` (the Strata fork starts on the next attempt). If it was serving and got stopped, the profile stays.

**API key** (this repo copy is sanitized — no inline key): `start-cocobot.cmd` reads it in this order: (1) `STRATA_API_KEY` environment variable, (2) `%USERPROFILE%\.hermes\secrets\strata-api-key`, (3) `config\api-key.txt`. Create one with, e.g., `openssl rand -hex 24`. The live copy on the PC keeps the key inline (historical source of truth).

**Minimal manual boot** (without the Strata fallback, just to test Basalt):

```bat
set PATH=<basalt>\win-tools\ninja;%PATH%
<basalt>\bin\basalt.exe serve --config <basalt>\basalt_config.json --api-key *** --python <python312>\python.exe
```

### 5. Verification

```bash
curl http://127.0.0.1:8097/health
```

Expected response (2026-12-04):

```json
{"status": "ok", "max_context": 524288, "model": "qwen4-35b", "images": true,
 "api_key": true, "loaded": true, "loading": false, "service": "basalt"}
```

- `/health` needs NO auth; `/v1/*` endpoints do (Bearer key).
- Server log: `<basalt>\serve.log` (start marker: `serve.log.start`); internal engine log: `C:\Users\<user>\.cache\basalt\<id>\engine.log`. Shortcut: `ver-log-basalt.bat` (live tail).
- Decode probe: 3 runs against `/v1/chat/completions` (the 1st cold run reads ~35% slower); warm short-context reference: 342-522 t/s.
- From WSL, reach the engine via the Windows NAT IP (not `127.0.0.1`): `ip route | grep default` → e.g. `http://172.23.176.1:8097`.
- The broker's `/health` (`:8791`) takes ~4 s (it queries processes/GPU): use `--max-time 15` if you poll it.

### 6. Hermes Agent integration (optional)

Provider `custom:strata` in the Hermes config: `base_url: http://127.0.0.1:8097/v1` (or the NAT IP if the agent lives in WSL), model `qwen4-35b`, API key from the secrets file above. Sampling comes from the pack's model card (thinking 1.0/0.95/20); Hermes' `reasoning_effort` travels on the request and the template maps it to system-turn sentences.

## Updaters (`../scripts/`)

Three `.bat` files with menus, pre-backup and automatic restore on failure. All accept prompt-free automation:

- `HERMES_UPDATER_CHOICE=1|2|3` — pick an option without the menu (agent path)
- `HERMES_UPDATER_NO_PAUSE=1` — no final pause
- `HERMES_UPDATER_FORCE=1` — (basalt only) overrides the same-version auto-cancel

**Common to all three:**

- They refuse to touch anything while the engine is running (`basalt.exe` / `strata.exe` / `llama-server.exe`); the Strata one stops them before backing up.
- The Strata one **protects `config\` and `start-cocobot.cmd`**: it excludes them from deployment and saves/restores them as-is (an update once overwrote them, 2026-10-15).
- **Keep `.bat`/`.cmd` files with CRLF endings**: LF breaks `goto`/labels («etiqueta no encontrada»).
- **Adjust the directory variables** at the top of each script (`BASALT_DIR`, `STRATA_DIR`, `LLAMA_DIR`, `BACKUP_BASE`, …) to your machine.
- Testing interactive menus from WSL doesn't work (`set /p` can't take redirected stdin): use `HERMES_UPDATER_CHOICE`.

### `actualizar-basalt.bat` — Basalt engine

| Option | What it does |
|---|---|
| [1] Archive | Downloads the latest `-windows-x64.zip`, backs up `bin\` to `backup-bin\`, merges `bin/serve/tools/data` with robocopy /MIR, writes the `basalt-release.txt` marker. **Does NOT touch `basalt_config.json` or `models\`** |
| [2] Compile | `git fetch --depth 1` + `reset --hard origin/main` + `win-tools\build.bat`; saves the previous SHA in `basalt-previous-sha.txt` (rollback: `git reset --hard <sha>`) |
| [3] Restore | Puts `bin\` back from `backup-bin\` |

Requirements: [2] needs WSL+git and `win-tools\ninja`; the archive needs driver R580+ and the CUDA 13 runtime (cudart/cuBLAS) on PATH. The menu queries GitHub on open and compares against the installed version (marker or `CMakeLists.txt`).

⚠️ With a Qwen4 pack: do not roll back to an archive/release older than the KV fix (see the gate in Installation). After updating, read the release's **Upgrading** section: removed/renamed flags and new `requirements.txt` deps (install them into the interpreter the serve uses). Contrast speed claims with their conditions before applying them.

### `actualizar-strata-nvfp4.bat` — sergqwer/strata-nvfp4 fork (profiles `normal`/`uncensored`)

| Option | What it does |
|---|---|
| [1] Release | Downloads the `strata-nvfp4-*-windows-x64.zip` bundle (~400 MB) **with SHA-256 verification** against the release digest, deploys over the installation preserving `.venv-serve\`, `pack\`, `models\`, `config\` and `start-cocobot.cmd`; re-applies the local `--use-temp-file` patch to `tools\nvfp4_convert.py`; updates `.venv-serve` deps; verifies with `strata.exe` (help) and `engine\BUILD.json` |
| [2] Restore | Menu of `strata-nvfp4-backup-<date>\` backups (config\ and start-cocobot.cmd are NOT restored from backup) |

**Why the fork and not upstream Strata**: the fork brings **low-RAM mode** (`--low-ram`/`--ram-budget`, slice page-lock — on 64 GB Windows upstream's `--mmap-experts` filled the RAM), the **conversation disk tier** (`--conversation-disk-*`, upstream PR #1937 unmerged) and RAM release under pressure. It rebases onto every upstream release, so staying on the fork loses no new features; moving to upstream would lose low-RAM + disk tier.

Requirements: fork installation (`engine\strata.exe`), `curl.exe`, PowerShell.

### `actualizar-llama-cpp.bat` — llama.cpp (`qwen4` profile and the classic GGUF setup)

| Option | What it does |
|---|---|
| [1] Official release | Detects the highest CUDA 13.x asset dynamically (`llama-*-bin-win-cuda-13.*-x64.zip` + `cudart-*`), installs into `LLAMA_DIR`, verifies `llama-server.exe --version` |
| [2] Build master | Clones/updates `llama.cpp-src`, CMake+Ninja with `-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=120` (Blackwell) and `-DGGML_CUDA_FA_ALL_QUANTS=ON` |
| [3] Restore | Menu of `llama-cpp-backup-<date>\` backups |

Restores the **video wrappers** (`ffmpeg.exe`/`ffprobe.exe` + `*_real.exe`, upstream anti-deadlock #24429) from the backup after installing; if a wrapper is lost, it aborts and restores automatically (never closes silently as «success»).

Requirements: [1] is download-only; [2] needs git, CMake, Ninja, `nvcc` (CUDA Toolkit 13.1) and Visual Studio Build Tools with C++ (`vcvars64.bat` is located via `vswhere`).

## Troubleshooting and known pitfalls

- **`!!!!` loops / failed needle with a Qwen4 pack** → build older than the KV fix `4dbca9ce`. Rebuild from `main` (path B). Don't load Qwen4 on releases < 0.7.0.
- **Engine refuses to boot (`resident-budget-gib too high`)** → multi-slot knobs enabled or budget out of band. Single user: no `--parallel`; leave the budget to `set-budget.ps1`.
- **Basalt won't start** → check `serve.log` after the `serve.log.start` marker. If it never reached `weights loaded`, the profile reverts to `normal` by itself. After a streak of failures, **reboot Windows** instead of retrying (page-locked memory state degrades).
- **Slow/stalled HF downloads** → per-IP CDN throttling. Native Windows + chunked curl with resume (see tip in Installation).
- **Video in Basalt** → it only reads video since v0.3.3 and needs the FFmpeg 8 shared DLLs next to `basalt.exe` (the cwd is not searched). Source: `BtbN/FFmpeg-Builds` releases (`ffmpeg-n8.1-latest-win64-gpl-shared-8.1.zip` → `*/bin/*.dll` to `<basalt>\bin\`). Verify in serve.log: `video on, FFmpeg 8`.
- **Config reverted by itself after an update** → the Strata updater protects `config\`; the Basalt one doesn't touch `basalt_config.json`. Compare with the `.bak-*` files and restore if needed.
- **Switching profiles invalidates parked dialogs** → conv-disk refuses KV from another model/engine/settings (`refused (another model, engine version or settings)`); the first turn pays a full re-read. Correct behavior, not a bug.
- **From WSL, bare `cmd.exe` is not on PATH** → invoke `/mnt/c/Windows/System32/cmd.exe /c "..."` with full Windows paths.
- **PowerShell via WSL interop** → StatusCode values arrive with CR (`200\r`): `tr -d '\r'` before comparing. For commands with quotes/`$`, use `-EncodedCommand` base64 UTF-16.
- **Two engines at once** → never: VRAM + page-locked RAM conflict. Handovers go through the broker `:8791` (`/v1/gpu-exec`, `async:true`) or manual stop.

## History and decisions (brief)

- **2026-12-04 — Basalt + Qwen4-35B-A3B NVFP4 + DFlash2 became the default.** Paired lossless A/B (512K kv int8 vs llama.cpp 256K): Basalt wins 2.0-4.7× decode, ~2.8-3.4× prefill, 7/7 long-context up to 392K, GPU vision 0.38 s, VRAM peak 30.1 GiB. DFlash2 injected with `convert.py --drafter` (reversible).
- **`qwen4` profile** (llama.cpp UD-Q4_K_XL, build b12980, vision on): kept as the A/B alternative and fallback — useful if Basalt fails or for parity benchmarks.
- **`normal`/`uncensored` profiles** (Strata fork + Qwen3.8-Flash-Next NVFP4-GPTQ): the previous default; boot fallback thanks to the low-RAM mode and disk tier that upstream lacks.
- **Background**: the box ran dense 27B (Qwen3.6/3.8-27B) until Oct 2026, then Qwen3.8-Flash-Next via the Strata fork (NVFP4-GPTQ + DFlash2/MTP) until Dec 2026. See the `strata-nvfp4-tuning` skill in the Hermes profile for the full performance ledger.

## File map

```
llm-stack/
├── README.md / README.en.md    ← this guide (ES / EN)
├── start-cocobot.cmd           ← per-profile engine router (sanitized copy, key via env/secrets)
├── basalt_config.json          ← live v2 config (Qwen4-35B-A3B NVFP4 + DFlash2, 512K, kv int8)
├── set-budget.ps1              ← dynamic resident budget on every boot
├── fallback-check.ps1          ← Basalt never loaded → profile to normal
├── qwen4-fallback-check.ps1    ← llama.cpp (qwen4) never loaded → profile to normal
├── volver-a-normal.cmd         ← manual revert to normal
└── ver-log-basalt.bat          ← live tail of serve.log
../scripts/
├── actualizar-basalt.bat       ← Basalt updater (archive / compile / restore)
├── actualizar-strata-nvfp4.bat ← sergqwer fork updater (SHA-256, protects config\)
└── actualizar-llama-cpp.bat    ← llama.cpp updater (CUDA 13.x release / master / restore)
```
