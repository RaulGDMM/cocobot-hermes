#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Ultima release ESTABLE de jesdga95/basalt para el actualizador de escritorio.

Imprime por stdout exactamente una linea (ASCII puro, lo parsea un .bat):
    TAG|DL_URL     (DL_URL vacio si la release no trae archive windows-x64)
    ERR|MOTIVO     (GitHub no consultable; el motivo NUNCA lleva parentesis
                    ni '!' porque lo consume actualizar-basalt.bat)

Cascada de fuentes:
  1. API GitHub con el token de `gh auth token` (limite 5000/h en vez de 60/h).
  2. API GitHub sin token (limite 60/h por IP).
  3. Feed atom de releases (github.com, NO consume cuota de API): descarta las
     test-builds del autor (tags con "-test") y comprueba con HEAD que el
     archive windows-x64 existe antes de devolver la entrada.

Lo invoca actualizar-basalt.bat (Escritorio) via `wsl -e python3`.
Copia de respaldo en el repo: scripts/basalt/basalt-gh-latest.py.
"""
import json
import re
import subprocess
import sys
import urllib.error
import urllib.request

REPO = "jesdga95/basalt"
API = "https://api.github.com/repos/" + REPO + "/releases/latest"
NANO_API = "https://api.github.com/repos/" + REPO + "/releases?per_page=30"
ATOM = "https://github.com/" + REPO + "/releases.atom"
DL_BASE = "https://github.com/" + REPO + "/releases/download/"
SUF = "-windows-x64.zip"
UA = {"User-Agent": "cocobot-basalt-updater"}


def gh_token():
    """Token del CLI gh de WSL (RaulGDMM); None si no hay o falla."""
    try:
        r = subprocess.run(["gh", "auth", "token"],
                           capture_output=True, text=True, timeout=15)
        t = r.stdout.strip()
        return t if r.returncode == 0 and t else None
    except Exception:
        return None


def api_release(tok):
    """Consulta releases/latest (excluye pre-releases); devuelve (tag, url_archive)."""
    h = dict(UA)
    if tok:
        h["Authorization"] = "Bearer " + tok
    req = urllib.request.Request(API, headers=h)
    with urllib.request.urlopen(req, timeout=20) as resp:
        r = json.load(resp)
    url = ""
    for a in r.get("assets", []):
        if a.get("name", "").endswith(SUF):
            url = a.get("browser_download_url", "")
            break
    return r["tag_name"], url


def atom_release():
    """Ultimo recurso sin cuota: feed atom. Saltamos tags '-test' (test-builds
    del autor, que el feed NO marca como pre-release) y verificamos con HEAD
    que el archive windows-x64 existe (nombrado basalt-<tag>-windows-x64.zip)."""
    req = urllib.request.Request(ATOM, headers=UA)
    with urllib.request.urlopen(req, timeout=20) as resp:
        xml = resp.read().decode("utf-8", "replace")
    for e in re.findall(r"<entry>(.*?)</entry>", xml, re.S):
        m = re.search(r"releases/tag/([^\"']+)", e)
        if not m:
            continue
        tag = m.group(1)
        if "-test" in tag:
            continue
        url = DL_BASE + tag + "/basalt-" + tag + SUF
        try:
            hreq = urllib.request.Request(url, method="HEAD", headers=UA)
            with urllib.request.urlopen(hreq, timeout=20):
                return tag, url
        except Exception:
            continue  # esa release no trae archive: probar la siguiente
    return None


def nano_release(tok):
    """Release MAS NUEVA con soporte Mistral 5: tag >= 0.9.0, o 'mistral5/m5n/
    nemochonk' en tag o cuerpo. Incluye pre-releases (la lista de /releases trae
    pre-releases y estables mezcladas, mas nuevas primero). Devuelve (tag, url)
    —url vacia si esa release no trae archive windows-x64— o None."""
    h = dict(UA)
    if tok:
        h["Authorization"] = "Bearer " + tok
    req = urllib.request.Request(NANO_API, headers=h)
    with urllib.request.urlopen(req, timeout=20) as resp:
        rels = json.load(resp)
    for r in rels:
        tag = r.get("tag_name", "")
        tl = tag.lower()
        body = (r.get("body") or "").lower()
        ver = re.match(r"v?(\d+)\.(\d+)\.(\d+)", tag)
        hot = bool(ver) and (int(ver.group(1)), int(ver.group(2)), int(ver.group(3))) >= (0, 9, 0)
        if hot or "mistral" in body or "mistral5" in tl or "m5n" in tl or "nemochonk" in tl or "nemochonk" in body:
            url = ""
            for a in r.get("assets", []):
                if a.get("name", "").endswith(SUF):
                    url = a.get("browser_download_url", "")
                    break
            return tag, url
    return None


def main():
    mode = (sys.argv[1] if len(sys.argv) > 1 else "").lower()
    errs = []
    tok = gh_token()
    if mode == "nano":
        got = None
        for label, t in ([("api-token", tok)] if tok else []) + [("api", None)]:
            try:
                got = nano_release(t)
                break
            except Exception as e:
                errs.append(label + ": " + type(e).__name__)
        if got:
            print(got[0] + "|" + got[1])
            return 0
        if errs:
            print("ERR|" + "; ".join(errs))
            return 0
        print("NONE|")
        return 0
    tries = []
    if tok:
        tries.append(("api-token", tok))
    tries.append(("api", None))
    for label, t in tries:
        try:
            tag, url = api_release(t)
            print(tag + "|" + url)
            return 0
        except urllib.error.HTTPError as e:
            errs.append(label + ": HTTP " + str(e.code))
        except Exception as e:
            errs.append(label + ": " + type(e).__name__)
    try:
        r = atom_release()
        if r:
            print(r[0] + "|" + r[1])
            return 0
        errs.append("atom: sin release estable con archive windows-x64")
    except Exception as e:
        errs.append("atom: " + type(e).__name__)
    print("ERR|" + "; ".join(errs))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())