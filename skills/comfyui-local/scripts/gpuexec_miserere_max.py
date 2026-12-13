#!/usr/bin/env python3
"""Miserere MAX — la de misa de Raúl: rehacer el Miserere en el techo de calidad local.

Veredicto de Raúl tras la ronda MAX: "este modo, aunque sea más lento, merece la
pena, porque las canciones tienen menos errores" -> el Miserere es el test duro
de dicción de la campaña (el latin "Miserere" fallo 3/3 en int8: "mi ser"/
"mi sered"/"mis heredas" = limite real del LM, no artefacto de Whisper).

A/B 2x2 a calidad MAX (BF16 + --loop-depth 3, masters FLAC):
  noabc (modo libre, el que prefiere Raúl) x semillas 9004-9005
  abc   (score-first, "algo más limpio" en fase 1) x semillas 9006-9007
Caption EXACTO de la fase 2 (CAP_M, castrato countertenor) + letra1_oratorio.txt.
Duración 240 (las tomas de fase 1 salieron 229-234 s).
Nota conocida: el plan del LM puede reescribir el timbre pedido (castrato->tenor).

UN swap: service start -> 4 runs -> service stop (libera VRAM antes del restore).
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

CAP_M = ("Baroque sacred oratorio in Spanish, solo castrato countertenor voice, ornate melismatic "
         "singing, slow wide vibrato, emotional delivery, harpsichord, chamber strings, pipe organ, "
         "64 BPM, D minor, solemn and mournful, Spanish-language vocals")

LYRF = rf"{LYR}\letra1_oratorio.txt"

JOBS = [
    ("mx-start", [EXE, "service", "start", "--loop-depth", "3", "--precision", "bf16"]),
    ("mx-noabc-9004", [EXE, "run", CAP_M, "--lyrics-file", LYRF,
                       "--duration", "240", "--seed", "9004",
                       "-o", rf"{OUT}\miserere-max-noabc-9004.flac", "--json"]),
    ("mx-noabc-9005", [EXE, "run", CAP_M, "--lyrics-file", LYRF,
                       "--duration", "240", "--seed", "9005",
                       "-o", rf"{OUT}\miserere-max-noabc-9005.flac", "--json"]),
    ("mx-abc-9006", [EXE, "run", CAP_M, "--lyrics-file", LYRF, "--abc",
                     "--duration", "240", "--seed", "9006",
                     "-o", rf"{OUT}\miserere-max-abc-9006.flac", "--json"]),
    ("mx-abc-9007", [EXE, "run", CAP_M, "--lyrics-file", LYRF, "--abc",
                     "--duration", "240", "--seed", "9007",
                     "-o", rf"{OUT}\miserere-max-abc-9007.flac", "--json"]),
    ("mx-stop", [EXE, "service", "stop"]),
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
    jobs = [(n, ["cmd", "/c", r"C:\Users\Public\am.cmd"] + c[1:]) for (n, c) in JOBS if not only or n in only]
    if not jobs:
        print(f"[mx] ningun job coincide con {only}", flush=True)
        return 2
    print(f"[mx] broker={BROKER} jobs={len(jobs)} {[n for n, _ in jobs]} (stagger 0.6s)", flush=True)
    threads = []
    for name, command in jobs:
        t = threading.Thread(target=post, args=(name, command))
        t.start()
        threads.append(t)
        time.sleep(0.6)
    for t in threads:
        t.join()
    ok = sum(1 for d in results.values() if d.get("exit_code") == 0)
    print(f"[mx] done: {ok}/{len(jobs)} exit 0", flush=True)
    with open("/root/workspace/morecci/flash/miserere_max_results.json", "w") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    return 0 if ok == len(jobs) else 1


if __name__ == "__main__":
    raise SystemExit(main())
