#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# ///
"""Generate songs locally through the OpenClaw ComfyUI broker (ACE Music V1 Flash).

ACE Music V1 Flash — looped Qwen3.5 2B LM + DSpark draft + 2B DiT + conv audio
decoder. Whole songs (up to 600 s) at 48 kHz stereo, vocals in 30 languages or
instrumental. Checkpoint: ace_music_v1_flash_int8_convrot.safetensors (Comfy-Org).

Native ComfyUI nodes: CheckpointLoaderSimple -> AceMusicFlashGenerateABC (optional)
-> TextEncodeAceMusicFlash -> EmptyAceMusicFlashLatentAudio -> KSampler (ab3)
-> VAEDecodeAudio -> SaveAudioAdvanced.

Modes:
  abc    score-first (official default, best structure): GenerateABC writes the
         YAML plan + ABC score, wired into TextEncodeAceMusicFlash.
  noabc  no score (fastest): TextEncode with use_abc=false, no ABC node.

NOTE: the broker swaps the GPU (stops llama-server, starts ComfyUI, runs the
job, restores llama-server) — the Hermes LLM goes offline for the duration.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import threading
import time
from pathlib import Path
from urllib import error as urlerror
from urllib import parse as urlparse
from urllib import request as urlrequest


DEFAULT_BROKER_URL = "http://172.23.176.1:8791"
DEFAULT_TIMEOUT_SECONDS = 1800
DEFAULT_STEPS = 15
DEFAULT_CFG = 1.0
DEFAULT_DURATION = 60.0

# Flash songs cap at 600 s (EmptyAceMusicFlashLatentAudio max / node schema).
HARD_MAX_DURATION = 600.0
# Caption + lyrics combined limit per the official template note.
MAX_PROMPT_CHARS = 4096

CKPT = "ace_music_v1_flash_int8_convrot.safetensors"


# ---------------------------------------------------------------------------
# Workflow builder (API format, mirrors official template audio_ace_music_flash)
# ---------------------------------------------------------------------------

def build_flash_workflow(
    *,
    caption: str,
    lyrics: str,
    filename_prefix: str,
    duration: float,
    seed: int,
    steps: int,
    cfg: float,
    sampler: str,
    mode: str,
    output_format: str = "mp3",
) -> dict[str, object]:
    """Build the ACE Music Flash text-to-music workflow (ComfyUI API format)."""
    workflow: dict[str, object] = {
        "1": {
            "class_type": "CheckpointLoaderSimple",
            "inputs": {"ckpt_name": CKPT},
        },
        "2": {
            "class_type": "PrimitiveStringMultiline",
            "inputs": {"value": caption},
        },
        "3": {
            "class_type": "PrimitiveStringMultiline",
            "inputs": {"value": lyrics},
        },
        "4": {
            "class_type": "PrimitiveFloat",
            "inputs": {"value": float(duration)},
        },
        "5": {
            "class_type": "SeedNode",
            "inputs": {"seed": seed},
        },
        "7": {
            "class_type": "TextEncodeAceMusicFlash",
            "inputs": {
                "clip": ["1", 1],
                "caption": ["2", 0],
                "lyrics": ["3", 0],
                "duration": ["4", 0],
                "seed": ["5", 0],
            },
        },
        "8": {
            "class_type": "EmptyAceMusicFlashLatentAudio",
            "inputs": {"seconds": ["7", 1], "batch_size": 1},
        },
        "9": {
            "class_type": "ConditioningZeroOut",
            "inputs": {"conditioning": ["7", 0]},
        },
        "10": {
            "class_type": "KSampler",
            "inputs": {
                "model": ["1", 0],
                "seed": ["5", 0],
                "positive": ["7", 0],
                "negative": ["9", 0],
                "latent_image": ["8", 0],
                "steps": steps,
                "cfg": cfg,
                "sampler_name": sampler,
                "scheduler": "simple",
                "denoise": 1.0,
            },
        },
        "11": {
            "class_type": "VAEDecodeAudio",
            "inputs": {"samples": ["10", 0], "vae": ["1", 2]},
        },
        "13": {
            "class_type": "SaveAudioAdvanced",
            "inputs": {
                "audio": ["11", 0],
                "filename_prefix": filename_prefix,
                "format": output_format,
                **({"format.quality": "V0"} if output_format == "mp3" else {}),
            },
        },
    }

    if mode == "abc":
        # Score-first: GenerateABC plan + score wired into TextEncode.
        # NOTE: esta build de ComfyUI exige en formato API TODOS los inputs del
        # schema aunque tengan default (smoke #2: "Required input is missing:
        # max_abc_tokens" / "use_abc") — el snippet del hub comfy.org los omitia.
        workflow["6"] = {
            "class_type": "AceMusicFlashGenerateABC",
            "inputs": {
                "clip": ["1", 1],
                "caption": ["2", 0],
                "lyrics": ["3", 0],
                "duration": ["4", 0],
                "seed": ["5", 0],
                "max_abc_tokens": 8192,
            },
        }
        workflow["7"]["inputs"]["abc"] = ["6", 0]
        workflow["7"]["inputs"]["plan_mode.plan"] = ["6", 1]
        workflow["7"]["inputs"]["use_abc"] = False
    else:
        # No score: fastest route (GUI equivalent = Ctrl+B on the ABC node).
        workflow["7"]["inputs"]["use_abc"] = False

    return workflow


# ---------------------------------------------------------------------------
# Network helpers (same pattern as generate_minimax_music3.py)
# ---------------------------------------------------------------------------

def request_json(
    method: str,
    url: str,
    payload: dict[str, object] | None = None,
    timeout: int = 30,
) -> dict[str, object]:
    headers = {"Accept": "application/json"}
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")
    request = urlrequest.Request(url, data=data, headers=headers, method=method)
    with urlrequest.urlopen(request, timeout=timeout) as response:
        raw = response.read().decode("utf-8")
    return json.loads(raw) if raw else {}


def request_json_with_retries(
    method: str,
    url: str,
    payload: dict[str, object] | None = None,
    *,
    timeout: int = 30,
    retries: int = 6,
    retry_delay: float = 0.4,
) -> dict[str, object]:
    last_error: Exception | None = None
    for attempt in range(1, retries + 1):
        try:
            return request_json(method, url, payload=payload, timeout=timeout)
        except urlerror.URLError as exc:
            last_error = exc
            reason = getattr(exc, "reason", None)
            if attempt == retries:
                raise
            if isinstance(reason, OSError):
                print(
                    f"Broker connection failed (attempt {attempt}/{retries}): {reason}; retrying...",
                    file=sys.stderr,
                )
                time.sleep(retry_delay * attempt)
                continue
            raise
        except ConnectionError as exc:
            last_error = exc
            if attempt == retries:
                raise
            print(
                f"Broker connection failed (attempt {attempt}/{retries}): {exc}; retrying...",
                file=sys.stderr,
            )
            time.sleep(retry_delay)
    if last_error:
        raise last_error
    raise RuntimeError("request_json_with_retries: unreachable")


def download_file(
    url: str,
    target_path: Path,
    timeout: int,
    retries: int = 15,
    retry_delay: float = 1.0,
) -> None:
    request = urlrequest.Request(url, headers={"Accept": "*/*"}, method="GET")
    last_error: Exception | None = None
    for attempt in range(1, retries + 1):
        try:
            with urlrequest.urlopen(request, timeout=timeout) as response:
                body = response.read()
            target_path.parent.mkdir(parents=True, exist_ok=True)
            target_path.write_bytes(body)
            return
        except urlerror.HTTPError as exc:
            last_error = exc
            if exc.code != 404 or attempt == retries:
                raise
        except Exception as exc:
            last_error = exc
            if attempt == retries:
                raise
        time.sleep(retry_delay)
    if last_error:
        raise last_error


# ---------------------------------------------------------------------------
# Core generation logic
# ---------------------------------------------------------------------------

def generate_song(
    *,
    broker_url: str,
    timeout_seconds: int,
    caption: str,
    lyrics: str,
    output_path: Path,
    duration: float,
    seed: int,
    steps: int,
    cfg: float,
    sampler: str,
    mode: str,
    output_format: str,
) -> str | None:
    """Generate one song. Returns an error message string, or None on success."""
    prefix = f"audio/openclaw-flash-{output_path.stem}-{seed}"

    workflow = build_flash_workflow(
        caption=caption,
        lyrics=lyrics,
        filename_prefix=prefix,
        duration=duration,
        seed=seed,
        steps=steps,
        cfg=cfg,
        sampler=sampler,
        mode=mode,
        output_format=output_format,
    )

    label = f"{mode}, seed={seed}, max={duration:.0f}s, {steps} steps, cfg={cfg}, {sampler}"

    payload = {
        "workflow": workflow,
        "timeout_seconds": timeout_seconds,
    }

    print(f"Sending to broker ({label})")

    try:
        response = request_json_with_retries(
            "POST",
            f"{broker_url}/v1/generate",
            payload=payload,
            timeout=timeout_seconds + 90,
        )
    except Exception as exc:
        return f"Error talking to broker: {exc}"

    if response.get("status") != "ok":
        return f"Broker error: {json.dumps(response, ensure_ascii=False)}"

    results = response.get("results") or []
    if not results:
        return "Broker returned no results."

    first_result = results[0]
    if first_result.get("error"):
        return f"Job error: {first_result['error']}"
    outputs = first_result.get("outputs") or []
    if not outputs:
        return "Broker result did not include output files."

    primary = outputs[0]
    query = urlparse.urlencode(
        {
            "type": primary.get("type", "output"),
            "subfolder": primary.get("subfolder", ""),
            "filename": primary.get("filename", ""),
        }
    )
    download_url = f"{broker_url}/v1/file?{query}"

    try:
        download_file(download_url, output_path, timeout=max(120, timeout_seconds))
    except Exception as exc:
        return f"Error downloading broker output: {exc}"

    print(f"Song saved: {output_path.resolve()}")
    print(f"SOURCE_FILENAME: {primary.get('filename')}")
    print(f"BROKER_PROMPT_ID: {first_result.get('prompt_id')}")
    return None


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate songs locally through the ComfyUI broker (ACE Music V1 Flash)"
    )
    parser.add_argument(
        "--caption", "-c", required=True,
        help="Style description (genre, mood, instruments, BPM, key, language). Not empty.",
    )
    parser.add_argument("--filename", "-f", required=True,
                        help="Output filename (e.g. song.mp3)")
    parser.add_argument("--lyrics", "-l", default="",
                        help="Lyrics with section tags ([Verse] [Chorus]). Empty = instrumental.")
    parser.add_argument("--lyrics-file", default=None,
                        help="UTF-8 lyrics file (overrides --lyrics)")
    parser.add_argument("--duration", "-d", type=float, default=DEFAULT_DURATION,
                        help=f"Max duration in seconds (1-{HARD_MAX_DURATION:.0f}, default {DEFAULT_DURATION:.0f}). "
                             "The model may end the song earlier.")
    parser.add_argument("--mode", choices=["abc", "noabc"], default="abc",
                        help="abc=score-first (official default, best structure); noabc=no score (fastest)")
    parser.add_argument("--steps", type=int, default=DEFAULT_STEPS,
                        help=f"KSampler steps (default {DEFAULT_STEPS}; official template value)")
    parser.add_argument("--cfg", type=float, default=DEFAULT_CFG,
                        help=f"CFG scale (default {DEFAULT_CFG}; official template value)")
    parser.add_argument("--sampler", default="ab3", choices=["ab3", "euler"],
                        help="KSampler sampler (official template: ab3)")
    parser.add_argument("--count", "-n", type=int, default=1,
                        help="Number of songs in one batch (default 1)")
    parser.add_argument("--seed", type=int, default=None,
                        help="Seed for reproducibility (random by default; batch uses seed+i)")
    parser.add_argument("--format", choices=["mp3", "flac", "wav"], default="mp3",
                        help="Output audio format (default mp3 V0)")
    parser.add_argument("--timeout-seconds", type=int, default=None, help="Broker timeout override")
    parser.add_argument("--broker-url", default=None, help="Broker base URL override")
    args = parser.parse_args()

    broker_url = (
        args.broker_url
        or os.environ.get("OPENCLAW_COMFYUI_LOCAL_BROKER_URL")
        or os.environ.get("OPENCLAW_BROKER_URL")
        or DEFAULT_BROKER_URL
    ).rstrip("/")

    timeout_seconds = args.timeout_seconds or int(
        os.environ.get("OPENCLAW_COMFYUI_LOCAL_TIMEOUT_SECONDS", str(DEFAULT_TIMEOUT_SECONDS))
    )

    if args.lyrics_file:
        lyrics = Path(args.lyrics_file).read_text(encoding="utf-8")
    else:
        lyrics = args.lyrics
    lyrics = lyrics.strip()

    if len(args.caption) + len(lyrics) > MAX_PROMPT_CHARS:
        print(
            f"WARNING: caption+lyrics = {len(args.caption) + len(lyrics)} chars "
            f"(official template limit ~{MAX_PROMPT_CHARS}); the model may truncate.",
            file=sys.stderr,
        )

    duration = max(1.0, min(args.duration, HARD_MAX_DURATION))
    count = max(1, min(args.count, 10))
    seed = args.seed if args.seed is not None else int(time.time() * 1000) % 2147483647
    output_path = Path(args.filename)

    kind = "with lyrics" if lyrics else "instrumental"
    count_label = f" x{count}" if count > 1 else ""
    print(f"Mode: ACE Music Flash ({args.mode}) | max {duration:.0f}s | {kind}{count_label}")
    print(f"Steps: {args.steps} | CFG: {args.cfg} | Sampler: {args.sampler} | Seed: {seed}")
    print(f"Broker: {broker_url}")

    if count == 1:
        err = generate_song(
            broker_url=broker_url,
            timeout_seconds=timeout_seconds,
            caption=args.caption,
            lyrics=lyrics,
            output_path=output_path,
            duration=duration,
            seed=seed,
            steps=args.steps,
            cfg=args.cfg,
            sampler=args.sampler,
            mode=args.mode,
            output_format=args.format,
        )
        if err:
            print(err, file=sys.stderr)
            return 1
        return 0

    # --- Batch mode: one job per song (broker batches them), unique seeds ---
    stem = output_path.stem
    suffix = output_path.suffix or ".mp3"
    parent = output_path.parent
    errors: list[str] = []
    errors_lock = threading.Lock()

    def worker(index: int) -> None:
        song_seed = seed + index
        song_path = parent / f"{stem}-{index + 1}{suffix}"
        err = generate_song(
            broker_url=broker_url,
            timeout_seconds=timeout_seconds,
            caption=args.caption,
            lyrics=lyrics,
            output_path=song_path,
            duration=duration,
            seed=song_seed,
            steps=args.steps,
            cfg=args.cfg,
            sampler=args.sampler,
            mode=args.mode,
            output_format=args.format,
        )
        if err:
            with errors_lock:
                errors.append(err)

    threads: list[threading.Thread] = []
    for i in range(count):
        thread = threading.Thread(target=worker, args=(i,))
        thread.start()
        threads.append(thread)

    for thread in threads:
        thread.join()

    if errors:
        for err in errors:
            print(err, file=sys.stderr)
        return 1

    print(f"All {count} songs generated successfully.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
