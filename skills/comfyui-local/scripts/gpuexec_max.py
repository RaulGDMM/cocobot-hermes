#!/usr/bin/env python3
"""Ronda MAX — receta ganadora r4c-adlib-4 (Perros vs Gatos) en el TECHO de calidad local.

Palancas de calidad (verificadas en serve --help + docs oficiales):
  - BF16 explicito (vLLM) + decoder F32 de la app  vs el int8_convrot de ComfyUI
  - --loop-depth 3: 40 capas de computo/token vs 32 (default 2); entrenado y
    ligeramente mejor en WildSongBench (6.509 vs 6.463)
  - Master FLAC lossless (entrega: MP3 320 transcodificado localmente con ffmpeg)

Receta EXACTA de la ganadora provisional: CAP_ORIG + letra_flash_guau.txt
(ad-lib "(¡Guau, guau!)" tras los 2 coros cantados). Semillas 9001-9003 (linaje
nuevo; las semillas NO reproducen entre backend/precision — es "misma receta,
tomas nuevas a maxima calidad").

UN swap: service start -> 3 runs -> service stop (libera VRAM antes del restore).
Jobs escalonados 0.6s para entrar en la ventana de batch de 5s preservando orden.
"""
import json
import sys
import threading
import time
import urllib.error
import urllib.request

BROKER = "http://172.23.176.1:8791"
EXE = r"C:\Program Files\ACE Music\acemusic.exe"
OUT = r"F:\ACE-Music\test\out"
LYR = r"F:\ACE-Music\test\lyrics"
TIMEOUT = 1800

CAP = ("Spanish-language hard rock stadium anthem, 110 BPM, E minor, epic and cinematic with "
       "orchestral symphonic elements and dynamic builds. Duet between two lead vocalists: a "
       "passionate male rock voice and a sharp female rock voice, trading verses "
       "call-and-response with harmonies. Vocal arrangement: Intro and Verse 1 and Pre-Chorus 1 "
       "sung by the male lead; Verse 2 and Pre-Chorus 2 by the female lead; the Bridge starts "
       "with the female and passes to the male; Final Chorus and Outro sung by both together "
       "with a big gang-vocal feel. Heavy electric guitars, punchy live drums, melodic bass, "
       "power-ballad anthemic choruses. The OOOOH sections are stadium crowd-style wordless "
       "chants. Energetic, satirical, festive rock with very clear Spanish diction.")

JOBS = [
    ("max-start", [EXE, "service", "start", "--loop-depth", "3", "--precision", "bf16"]),
    ("max-run-9001", [EXE, "run", CAP, "--lyrics-file", rf"{LYR}\letra_flash_guau.txt",
                      "--duration", "270", "--seed", "9001",
                      "-o", rf"{OUT}\perros-max-9001.flac", "--json"]),
    ("max-run-9002", [EXE, "run", CAP, "--lyrics-file", rf"{LYR}\letra_flash_guau.txt",
                      "--duration", "270", "--seed", "9002",
                      "-o", rf"{OUT}\perros-max-9002.flac", "--json"]),
    ("max-run-9003", [EXE, "run", CAP, "--lyrics-file", rf"{LYR}\letra_flash_guau.txt",
                      "--duration", "270", "--seed", "9003",
                      "-o", rf"{OUT}\perros-max-9003.flac", "--json"]),
    ("max-stop", [EXE, "service", "stop"]),
]

results = {}
lock = threading.Lock()


def post(name, command):
    payload = json.dumps({"command": command, "timeout_seconds": TIMEOUT}).encode("utf-8")
    req = urllib.request.Request(
        f"{BROKER}/v1/gpu-exec", data=payload,
        headers={"Content-Type": "application/json"}, method="POST")
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT + 120) as r:
            d = json.loads(r.read().decode("utf-8", errors="replace"))
        dt = time.time() - t0
        with lock:
            results[name] = d
        print(f"[{name}] exit={d.get('exit_code')} t={dt:.0f}s", flush=True)
        out = (d.get("stdout") or "").strip()
        err = (d.get("stderr") or "").strip()
        if out:
            print(f"[{name}] stdout: {out[-1500:]}", flush=True)
        if err:
            print(f"[{name}] stderr: {err[-1500:]}", flush=True)
    except urllib.error.HTTPError as e:
        # El broker devuelve 500 cuando exit_code != 0, PERO incluye stdout/stderr en el body.
        body = e.read().decode("utf-8", errors="replace")
        dt = time.time() - t0
        try:
            d = json.loads(body)
        except Exception:
            d = {"error": body[:3000]}
        with lock:
            results[name] = d
        print(f"[{name}] HTTP {e.code} t={dt:.0f}s exit={d.get('exit_code')}", flush=True)
        out = (d.get("stdout") or "").strip()
        err = (d.get("stderr") or "").strip()
        if out:
            print(f"[{name}] stdout: {out[-3000:]}", flush=True)
        if err:
            print(f"[{name}] stderr: {err[-3000:]}", flush=True)
        if d.get("error"):
            print(f"[{name}] broker error: {d['error']}", flush=True)
    except Exception as e:
        dt = time.time() - t0
        with lock:
            results[name] = {"error": str(e)}
        print(f"[{name}] ERROR t={dt:.0f}s: {e}", flush=True)


def main():
    only = sys.argv[1:]
    # Todos los jobs por C:\Users\Public\am.cmd (wrapper: ACEMUSIC_PYTHON ->
    # C:\acemusic-venv ASCII + TMP/TEMP/TRITON/INDUCTOR caches ASCII; fix
    # xgrammar/tvm-ffi + triton con usuario Windows "Raul").
    jobs = [(n, ["cmd", "/c", r"C:\Users\Public\am.cmd"] + c[1:]) for (n, c) in JOBS if not only or n in only]
    if not jobs:
        print(f"[max] ningun job coincide con {only}", flush=True)
        return 2
    print(f"[max] broker={BROKER} jobs={len(jobs)} {[n for n, _ in jobs]} (stagger 0.6s)", flush=True)
    threads = []
    for name, command in jobs:
        t = threading.Thread(target=post, args=(name, command))
        t.start()
        threads.append(t)
        time.sleep(0.6)  # stagger: preservar orden de llegada en la ventana de 5s
    for t in threads:
        t.join()
    ok = sum(1 for d in results.values() if d.get("exit_code") == 0)
    print(f"[max] done: {ok}/{len(jobs)} exit 0", flush=True)
    with open("/root/workspace/morecci/flash/max_results.json", "w") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    return 0 if ok == len(jobs) else 1


if __name__ == "__main__":
    raise SystemExit(main())
