#!/usr/bin/env python3
"""Fase 2 — tests de la app ACE Music V1 Flash via broker /v1/gpu-exec.

El broker para llama-server (mi motor), ejecuta los jobs en SECUENCIA dentro de
un único swap y restaura el motor al final. Jobs escalonados ~0.6s para entrar
en la ventana de batch de 5s preservando orden:

  smoke (30s jazz piano)  -> valida stack app (servicio, modelos F:, BF16+vLLM)
  V2    villancico --cover reyes_villancico_ref.mp3 (130s, seed 424242)
  M2    Miserere --cover ref_crucifixus_np.wav Moreschi (240s, seed 888888)

Cada canción termina con `service stop` para liberar VRAM antes del restore.
Salidas a F:\ACE-Music\test\out\ (= /mnt/f/ACE-Music/test/out en WSL).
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
REFS = r"F:\ACE-Music\test\refs"
LYR = r"F:\ACE-Music\test\lyrics"
TIMEOUT = 1800

CAP_V = ("Traditional Spanish Christmas villancico pastorela, festive and joyful singalong, "
         "120 BPM, C major, clear lead male vocal with festive mixed choir, nylon-string guitar, "
         "pandereta, castanets, sleigh bells, bright and playful, very clear Spanish diction, "
         "Spanish-language vocals")
CAP_M = ("Baroque sacred oratorio in Spanish, solo castrato countertenor voice, ornate melismatic "
         "singing, slow wide vibrato, emotional delivery, harpsichord, chamber strings, pipe organ, "
         "64 BPM, D minor, solemn and mournful, Spanish-language vocals")

JOBS = [
    # 13-dic v2 — UN solo swap: service start (modelos cargados una vez) ->
    # registro SheetSage2 (necesita el servicio corriendo) -> V2 -> M2
    # (reutilizan el servicio, sin recargas) -> stop final.
    ("ss-start", [EXE, "service", "start"]),
    ("ss-reg", [EXE, "sheetsage2", r"F:\ACE-Music\sheetsage2"]),
    ("v2-run", [EXE, "run", CAP_V, "--lyrics-file", rf"{LYR}\letra_fachas_v3.txt",
                "--cover", rf"{REFS}\reyes_villancico_ref.mp3", "--duration", "130",
                "--seed", "424242", "--format", "mp3",
                "-o", rf"{OUT}\vill_flash_cover_reyes.mp3", "--json"]),
    ("m2-run", [EXE, "run", CAP_M, "--lyrics-file", rf"{LYR}\letra1_oratorio.txt",
                "--cover", rf"{REFS}\ref_crucifixus_np.wav", "--duration", "240",
                "--seed", "888888", "--format", "mp3",
                "-o", rf"{OUT}\miserere_flash_moreschi.mp3", "--json"]),
    ("fin-stop", [EXE, "service", "stop"]),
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
    # Fix 13-dic: todos los jobs pasan por C:\Users\Public\am.cmd (wrapper:
    # ACEMUSIC_PYTHON -> C:\acemusic-venv ASCII + TMP/TEMP ASCII; fix xgrammar/
    # tvm-ffi con usuario "Raúl"). C:\ raiz NO es escribible desde WSL -> Public.
    jobs = [(n, ["cmd", "/c", r"C:\Users\Public\am.cmd"] + c[1:]) for (n, c) in JOBS if not only or n in only]
    if not jobs:
        print(f"[fase2] ningun job coincide con {only}", flush=True)
        return 2
    print(f"[fase2] broker={BROKER} jobs={len(jobs)} {[n for n, _ in jobs]} (stagger 0.6s)", flush=True)
    threads = []
    for name, command in jobs:
        t = threading.Thread(target=post, args=(name, command))
        t.start()
        threads.append(t)
        time.sleep(0.6)  # stagger: preservar orden de llegada en la ventana de 5s
    for t in threads:
        t.join()
    ok = sum(1 for d in results.values() if d.get("exit_code") == 0)
    print(f"[fase2] done: {ok}/{len(jobs)} exit 0", flush=True)
    with open("/root/workspace/morecci/flash/fase2_results.json", "w") as f:
        json.dump(results, f, indent=2, ensure_ascii=False)
    return 0 if ok == len(jobs) else 1


if __name__ == "__main__":
    raise SystemExit(main())
