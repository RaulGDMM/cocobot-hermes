#!/usr/bin/env python3
"""Espera hasta que LLM + broker + ComfyUI estén idle de forma continua.

Exit codes:
  0  idle confirmado
  3  timeout o actividad presente (no proceder)
  4  endpoints no soportados / estado no determinable
  1  error de uso o interno

No imprime claves ni contenido de generaciones.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path
from urllib import parse as urlparse
from urllib import request as urlrequest
from urllib import error as urlerror

EXIT_OK = 0
EXIT_TIMEOUT = 3
EXIT_UNSUPPORTED = 4
EXIT_ERROR = 1


def get_json(url: str, key: str | None = None, timeout: float = 4.0):
    headers = {"x-api-key": key} if key else {}
    req = urlrequest.Request(url, headers=headers)
    try:
        with urlrequest.urlopen(req, timeout=timeout) as response:
            return json.loads(response.read().decode("utf-8", "replace")), None, response.status
    except urlerror.HTTPError as exc:
        code = exc.code
        exc.close()
        return None, f"HTTP {code}", code
    except Exception as exc:
        return None, f"{type(exc).__name__}: {exc}", None


WINDOWS_CURL = Path("/mnt/c/Windows/System32/curl.exe")


def get_json_windows(url: str, timeout: float = 5.0):
    """Sonda desde Windows cuando WSL no alcanza el loopback de Windows."""
    if not WINDOWS_CURL.exists():
        return None, "windows_curl_unavailable", None
    parsed = urlparse.urlparse(url)
    if parsed.hostname in ("172.23.176.1", "host.docker.internal"):
        url = urlparse.urlunparse(parsed._replace(netloc=parsed.netloc.replace(parsed.hostname, "127.0.0.1")))
    try:
        result = subprocess.run(
            [str(WINDOWS_CURL), "-sS", "-m", str(max(1, int(timeout))), "-w", "\n%{http_code}", url],
            capture_output=True,
            text=True,
            timeout=timeout + 8,
        )
    except Exception as exc:
        return None, f"windows_curl:{type(exc).__name__}", None
    body, _, code_text = result.stdout.rpartition("\n")
    try:
        code = int(code_text.strip())
    except (TypeError, ValueError):
        code = None
    if result.returncode != 0:
        return None, f"windows_curl_rc={result.returncode}", code
    if code is not None and code >= 400:
        return None, f"HTTP {code}", code
    try:
        return json.loads(body), None, code
    except Exception as exc:
        return None, f"windows_json:{type(exc).__name__}", code


def get_json_auto(url: str, timeout: float = 5.0):
    if WINDOWS_CURL.exists():
        return get_json_windows(url, timeout=timeout)
    return get_json(url, timeout=timeout)


def as_int(value, default=0):
    try:
        return int(value or 0)
    except (TypeError, ValueError):
        return default


def parse_status(data):
    concurrency = data.get("concurrency") or {}
    activity = data.get("activity") or {}
    startup = data.get("startup") or {}
    reasons = []
    if data.get("loading") or startup.get("state") == "loading":
        reasons.append("engine_loading")
    running = as_int(concurrency.get("running"))
    queued = as_int(concurrency.get("queued"))
    in_flight = as_int(activity.get("in_flight"))
    if running:
        reasons.append(f"running={running}")
    if queued:
        reasons.append(f"queued={queued}")
    if in_flight:
        reasons.append(f"in_flight={in_flight}")
    return {
        "complete": True,
        "idle": not reasons,
        "adapter": "basalt:/v1/status",
        "reasons": reasons,
        "unsupported": False,
    }


def parse_metrics(data):
    live = data.get("live") or {}
    engine = data.get("engine") or {}
    slots = live.get("slots") or {}
    state = str(live.get("state") or "").lower()
    active = as_int(slots.get("active"))
    queue_depth = as_int(slots.get("queue_depth"))
    queued = as_int(live.get("queued"))
    running = as_int(engine.get("running"))
    reasons = []
    if state and state != "idle":
        reasons.append(f"live_state={state}")
    if active:
        reasons.append(f"slots_active={active}")
    if queue_depth:
        reasons.append(f"queue_depth={queue_depth}")
    if queued:
        reasons.append(f"queued={queued}")
    if running:
        reasons.append(f"engine_running={running}")
    if not state and not any((active, queue_depth, queued, running)):
        return {"complete": False, "idle": False, "adapter": "strata:/metrics", "reasons": ["metrics_without_live"], "unsupported": False}
    return {
        "complete": True,
        "idle": not reasons,
        "adapter": "strata:/metrics",
        "adapter_note": "metrics",
        "reasons": reasons,
        "unsupported": False,
    }


def parse_slots(data):
    if not isinstance(data, list):
        return {"complete": False, "idle": False, "adapter": "llama.cpp:/slots", "reasons": ["slots_not_a_list"], "unsupported": False}
    busy = []
    for slot in data:
        if not isinstance(slot, dict):
            continue
        state = str(slot.get("state") or "idle").lower()
        if slot.get("is_processing") or state not in ("", "idle", "stopped"):
            busy.append(slot.get("id", "?"))
    return {
        "complete": True,
        "idle": not busy,
        "adapter": "llama.cpp:/slots",
        "reasons": [f"slot_{slot_id}_busy" for slot_id in busy],
        "unsupported": False,
    }


def engine_poll(base: str, key: str | None):
    # Si está cargando, no declaring unsupported aunque los endpoints aún no estén listos.
    health, _, _ = get_json(base + "/health", timeout=3.0)
    if isinstance(health, dict) and health.get("loading"):
        return {"complete": True, "idle": False, "adapter": "health:loading", "reasons": ["loading"], "unsupported": False}
    errors = []
    unsupported_codes = []
    for path, parser in (("/v1/status", parse_status), ("/metrics", parse_metrics), ("/slots", parse_slots)):
        data, error, code = get_json(base + path, key=key, timeout=4.0)
        if data is not None:
            return parser(data)
        errors.append(f"{path}:{error}")
        if code in (404, 405):
            unsupported_codes.append(code)
    unsupported = len(unsupported_codes) == 3
    return {
        "complete": False,
        "idle": False,
        "adapter": "unknown",
        "reasons": errors,
        "unsupported": unsupported,
    }


def parse_broker_log(path: str | None):
    if not path:
        return {"reasons": [], "uncertain": False, "complete": True}
    log_path = Path(path)
    if not log_path.exists():
        return {"reasons": [], "uncertain": False, "complete": True}
    try:
        size = log_path.stat().st_size
        with log_path.open("rb") as handle:
            # Lee el log completo si es razonable; si es gigante, al menos 16 MB finales.
            handle.seek(0 if size <= 64 * 1024 * 1024 else size - 16 * 1024 * 1024)
            text = handle.read().decode("utf-8", "replace")
    except Exception as exc:
        return {"reasons": [f"broker_log_read_error:{type(exc).__name__}"], "uncertain": True, "complete": False}

    gpu_jobs = set()
    gpu_batch = False
    media_batch = False
    relay = False
    uncertain = False
    for line in text.splitlines():
        # Un reinicio del broker invalida todos los jobs activos del proceso anterior.
        if "Worker thread started" in line or "gpu-exec worker thread started" in line or "Listening on http://0.0.0.0:8791" in line:
            gpu_jobs.clear()
            gpu_batch = False
            media_batch = False
            relay = False
            uncertain = False
        if "gpu-exec batch:" in line:
            gpu_batch = True
        if "Restarting llama-server after gpu-exec batch" in line or "llama-server restored and ready after gpu-exec batch" in line or "Finished gpu-exec batch" in line:
            gpu_batch = False
        if "Starting Strata server" in line:
            relay = True
        if "Strata server loaded and healthy" in line or "loaded and healthy" in line:
            relay = False
        if "llama-server restored and ready" in line:
            relay = False
            gpu_batch = False
        if "Starting batch of" in line:
            media_batch = True
        if "Finished batch" in line or "Worker exception" in line:
            media_batch = False
        match = re.search(r"gpu-exec ([0-9a-fA-F-]{16,}): (starting command|running command)", line)
        if match:
            gpu_jobs.add(match.group(1))
        match = re.search(r"gpu-exec ([0-9a-fA-F-]{16,}): (exit_code|TIMED OUT|Command not found|Command timed out)", line)
        if match:
            gpu_jobs.discard(match.group(1))
        if "gpu-exec worker exception" in line and (gpu_jobs or gpu_batch):
            uncertain = True
    reasons = []
    if gpu_jobs:
        reasons.append(f"gpu_exec_jobs={len(gpu_jobs)}")
    if gpu_batch:
        reasons.append("gpu_exec_batch_active")
    if media_batch:
        reasons.append("comfy_batch_active")
    if relay:
        reasons.append("strata_relay_active")
    return {"reasons": reasons, "uncertain": uncertain, "complete": not uncertain}


def broker_poll(base: str, comfy_base: str, log_path: str | None):
    data, error, _ = get_json_auto(base + "/health", timeout=10.0)
    if not isinstance(data, dict):
        return {"complete": False, "idle": False, "adapter": "broker_unavailable", "reasons": [f"broker:{error}"]}
    reasons = []
    queue_size = as_int(data.get("queue_size"))
    gpu_queue_size = as_int(data.get("gpu_exec_queue_size"))
    if queue_size:
        reasons.append(f"broker_queue={queue_size}")
    if gpu_queue_size:
        reasons.append(f"gpu_exec_queue={gpu_queue_size}")
    for field in ("gpu_exec_active", "batch_active", "comfy_active"):
        if data.get(field):
            reasons.append(f"broker_{field}={data.get(field)}")
    log_state = parse_broker_log(log_path)
    reasons.extend(log_state["reasons"])
    complete = log_state["complete"]

    comfy_running = bool(data.get("comfy_running"))
    if comfy_running:
        comfy_data, comfy_error, _ = get_json_auto(comfy_base + "/queue", timeout=3.0)
        if isinstance(comfy_data, dict):
            running = len(comfy_data.get("queue_running") or [])
            pending = len(comfy_data.get("queue_pending") or [])
            if running:
                reasons.append(f"comfy_running_jobs={running}")
            if pending:
                reasons.append(f"comfy_pending_jobs={pending}")
        else:
            reasons.append(f"comfy_queue_unavailable:{comfy_error}")
            complete = False
    # ComfyUI apagado según el broker + colas/log vacíos = sin media administrada activa.
    return {
        "complete": complete,
        "idle": not reasons,
        "adapter": "broker+comfy",
        "reasons": reasons,
    }


def poll_once(args):
    engine = engine_poll(args.engine_base, args.api_key)
    broker = broker_poll(args.broker_base, args.comfy_base, args.broker_log)
    complete = engine["complete"] and broker["complete"]
    idle = complete and engine["idle"] and broker["idle"]
    return {
        "complete": complete,
        "idle": idle,
        "unsupported": engine.get("unsupported", False),
        "engine": engine,
        "broker": broker,
        "reasons": engine.get("reasons", []) + broker.get("reasons", []),
    }


def wait_for_idle(args):
    started = time.monotonic()
    quiet_since = None
    last_signature = None
    last_log = 0.0
    while True:
        state = poll_once(args)
        now = time.monotonic()
        signature = (state["engine"]["adapter"], state["engine"]["idle"], state["broker"]["idle"], tuple(state["reasons"]))
        if signature != last_signature or now - last_log >= 15:
            quiet_for = 0.0 if quiet_since is None else now - quiet_since
            print(
                f"IDLE_WAIT t={now-started:.1f}s engine={state['engine']['adapter']} "
                f"engine_idle={state['engine']['idle']} broker_idle={state['broker']['idle']} "
                f"quiet={quiet_for:.1f}s reasons={state['reasons']}",
                flush=True,
            )
            last_signature = signature
            last_log = now
        if state["idle"]:
            if args.once or args.quiet_seconds <= 0:
                return EXIT_OK, state
            if quiet_since is None:
                quiet_since = now
            elif now - quiet_since >= args.quiet_seconds:
                return EXIT_OK, state
        else:
            quiet_since = None
        if state["unsupported"] and state["broker"]["complete"] and state["broker"]["idle"]:
            return EXIT_UNSUPPORTED, state
        if args.once:
            return EXIT_TIMEOUT, state
        if now - started >= args.timeout:
            return EXIT_TIMEOUT, state
        time.sleep(min(args.interval, max(0.0, args.timeout - (now - started))))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine-base", default="http://172.23.176.1:8097")
    parser.add_argument("--broker-base", default="http://127.0.0.1:8791")
    parser.add_argument("--comfy-base", default="http://127.0.0.1:8000")
    parser.add_argument("--broker-log", default="/mnt/e/Workspace/Hermes/comfyui-broker.log")
    parser.add_argument("--api-key-file", default="/root/.hermes/secrets/strata-api-key")
    parser.add_argument("--quiet-seconds", type=float, default=5.0)
    parser.add_argument("--timeout", type=float, default=600.0)
    parser.add_argument("--interval", type=float, default=2.0)
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--report", help="JSON opcional con el estado final")
    args = parser.parse_args()
    if args.api_key_file and Path(args.api_key_file).exists():
        args.api_key = Path(args.api_key_file).read_text(encoding="utf-8").strip()
    else:
        args.api_key = None
    started = time.monotonic()
    rc, state = wait_for_idle(args)
    if args.report:
        Path(args.report).write_text(json.dumps({"rc": rc, "state": state}, ensure_ascii=False, indent=2), encoding="utf-8")
    if rc == EXIT_OK:
        print(f"IDLE_WAIT: READY elapsed={time.monotonic() - started:.1f}s", flush=True)
    elif rc == EXIT_UNSUPPORTED:
        print("IDLE_WAIT: UNSUPPORTED", flush=True)
    else:
        print("IDLE_WAIT: NOT_READY", flush=True)
    return rc


if __name__ == "__main__":
    sys.exit(main())
