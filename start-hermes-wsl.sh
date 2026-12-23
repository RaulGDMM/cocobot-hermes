#!/usr/bin/env bash
set -euo pipefail

# ========================================
# Hermes Agent WSL Gateway Startup Script
# ========================================

# Ensure ~/.local/bin is on PATH (uv, hermes, etc.)
export PATH="$HOME/.local/bin:$PATH"

USE_MODEL="${USE_MODEL:-qwen38_flashnext_nvfp4}"
case "${USE_MODEL}" in
  qwen38_flashnext_nvfp4) ;;
  *) echo "[!] Modelo no soportado: ${USE_MODEL}. Usa qwen38_flashnext_nvfp4." >&2; exit 1 ;;
esac
USE_BROWSER_TOOL="${USE_BROWSER_TOOL:-on}"
USE_TAILSCALE="${USE_TAILSCALE:-off}"

LLAMA_PORT=30000
IS_STRATA=0
if [[ "${USE_MODEL}" == "qwen38_flashnext_nvfp4" ]]; then
  IS_STRATA=1
  LLAMA_PORT=8097
fi
# Resolve Windows host IP (WSL gateway) — replaces old host.docker.internal
LLAMA_HOST="$(ip route show default | awk '{print $3}')"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STRATA_START_CMD="$SCRIPT_DIR/../Openclaw/strata-nvfp4/strata-nvfp4/start-cocobot.cmd"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/load-copilot-work-account.sh"
CLEANUP_DONE=0
HERMES_BIN=""
TAILSCALE_STARTED=0

resolve_hermes_runtime() {
  local candidate
  candidate="$(command -v hermes 2>/dev/null || true)"

  if [[ -z "${candidate}" ]]; then
    # Try the default install location
    if [[ -x "$HOME/.local/bin/hermes" ]]; then
      candidate="$HOME/.local/bin/hermes"
    else
      echo "[!] No se encontro el binario hermes en WSL"
      echo "    Instalar con: curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash"
      exit 1
    fi
  fi

  HERMES_BIN="${candidate}"
  echo "[hermes] bin: ${HERMES_BIN}"
  "${HERMES_BIN}" --version
}

wait_for_llama_server() {
  local name="llama-server" max_wait=180
  if (( IS_STRATA )); then name="Strata"; max_wait=300; fi
  echo "[hermes] Esperando a ${name} en ${LLAMA_HOST}:${LLAMA_PORT}..."
  local waited=0
  while (( waited < max_wait )); do
    if (( IS_STRATA )); then
      # Strata responde /health aunque el motor haya muerto: exigir loaded=true; muse (llama.cpp) expone /v1/models con "id"
      if curl -sf "http://${LLAMA_HOST}:${LLAMA_PORT}/health" 2>/dev/null | grep -Eq '"loaded": ?true' \
         || curl -sf "http://${LLAMA_HOST}:${LLAMA_PORT}/v1/models" 2>/dev/null | grep -q '"id"'; then
        echo "[OK] ${name} listo"
        return 0
      fi
    elif curl -sf "http://${LLAMA_HOST}:${LLAMA_PORT}/health" >/dev/null 2>&1; then
      echo "[OK] ${name} listo"
      return 0
    fi
    sleep 3
    waited=$((waited + 3))
    if (( waited % 15 == 0 )); then
      echo "  Esperando ${name}... (${waited}s)"
    fi
  done
  echo "[!] ${name} no responde tras ${max_wait}s. Continuando de todas formas..."
  return 1
}

# Copia STRATA_API_KEY de start-cocobot.cmd (fuente de verdad) a ~/.hermes/.env
sync_strata_api_key() {
  local key env_file="$HOME/.hermes/.env"
  key="$(grep -oE 'STRATA_API_KEY=[^"[:space:]]+' "$STRATA_START_CMD" 2>/dev/null | head -1 | cut -d= -f2 | tr -d '\r')"
  if [[ -z "$key" ]]; then
    echo "[!] No se encontro STRATA_API_KEY en $STRATA_START_CMD"
    return 1
  fi
  touch "$env_file" && chmod 600 "$env_file"
  if grep -q '^STRATA_API_KEY=' "$env_file"; then
    sed -i "s|^STRATA_API_KEY=.*|STRATA_API_KEY=${key}|" "$env_file"
  else
    printf '\nSTRATA_API_KEY=%s\n' "$key" >> "$env_file"
  fi
  echo "[config] STRATA_API_KEY sincronizada en ~/.hermes/.env"
}

# Conmuta model/auxiliares entre custom:llama-server (:30000) y custom:strata (:8097).
# El bloque custom_providers no se toca salvo para crear la entrada strata.
switch_llm_backend() {
  local target="$1"
  SWITCH_TO="$target" LLAMA_HOST="$LLAMA_HOST" python3 - "$HOME/.hermes/config.yaml" <<'PY'
import os, re, sys
path = sys.argv[1]
to_strata = os.environ["SWITCH_TO"] == "strata"
host = os.environ["LLAMA_HOST"]
with open(path, encoding="utf-8") as f:
    lines = f.read().split("\n")
out, in_cp, cp_idx, has_strata = [], False, None, False
for line in lines:
    # Top-level keys start with a letter/underscore at column 0. Entries of a
    # column-0 sequence ("- api_key: ...") also start at column 0 but begin
    # with '-', so they must NOT close the block — otherwise the scan exits
    # custom_providers early, misses "name: strata", and re-inserts a
    # duplicate indented block every boot (2026-10-26 YAML corruption).
    if re.match(r"^[A-Za-z_]", line):
        in_cp = line.startswith("custom_providers:")
        if in_cp:
            cp_idx = len(out)
    if in_cp:
        if re.match(r"^\s*(-\s*)?name:\s*strata\s*$", line):
            has_strata = True
    elif to_strata:
        line = line.replace("provider: custom:llama-server", "provider: custom:strata")
        line = re.sub(r"(base_url: http://[^/:\s]+):30000/v1", r"\1:8097/v1", line)
    else:
        line = line.replace("provider: custom:strata", "provider: custom:llama-server")
        line = re.sub(r"(base_url: http://[^/:\s]+):8097/v1", r"\1:30000/v1", line)
    out.append(line)
if not has_strata and cp_idx is not None:
    # Insert using the SAME sequence style the block already uses: mixing a
    # column-0 "-" entry into a 2-space-indented block (or vice versa) is a
    # YAML parse error and was silently corrupting config.yaml every boot.
    nxt = out[cp_idx + 1] if cp_idx + 1 < len(out) else ""
    if nxt.startswith("-"):
        block = [
            "- api_key: ''",
            "  api_mode: chat_completions",
            f"  base_url: http://{host}:8097/v1",
            "  key_env: STRATA_API_KEY",
            "  models:",
            "  - qwen3.8-flash-next-nvfp4",
            "  name: strata",
        ]
    else:
        block = [
            "  - api_key: ''",
            "    api_mode: chat_completions",
            f"    base_url: http://{host}:8097/v1",
            "    key_env: STRATA_API_KEY",
            "    models:",
            "      - qwen3.8-flash-next-nvfp4",
            "    name: strata",
        ]
    out[cp_idx + 1:cp_idx + 1] = block
with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(out))
print(f"[config] backend LLM -> custom:{'strata' if to_strata else 'llama-server'}")
PY
}

# Kill any gateway process regardless of how it was invoked.  "hermes gateway
# run" (our own launcher) and the Desktop app's own restart-after-update flow
# (which shells out to "<venv>/bin/python -m hermes_cli.main gateway run
# --replace" directly, bypassing the hermes wrapper) look completely
# different in `ps`, so a naive `pkill -f "hermes gateway"` only ever matched
# the first form. When the Desktop app updated Hermes and tried to restart
# the gateway itself, its process survived every cleanup pass here and our
# own gateway loop kept colliding with it ("Another gateway instance is
# already running"), crash-looping 5x and aborting (#issue: post-update
# gateway restart deadlock). Match both invocation shapes.
#
# 2026-09-01 fix: pkill -f matched FULL COMMAND LINES — so ANY agent terminal
# command containing the literal string "hermes gateway" (e.g. diagnostics
# like `ps aux | grep "hermes gateway"`) was SIGTERM-killed every time the
# launcher loop restarted the gateway. That made the agent's own commands
# die mid-execution during crash loops. Use `pkill -x hermes` (exact
# comm/name match: only the real gateway wrapper process) plus a targeted
# -f pattern that is specific enough not to match diagnostics.
kill_stale_gateway() {
  # Exact-name: only the real `hermes` wrapper binary (never agent terminals).
  pkill -x hermes 2>/dev/null || true
  # Venv-direct invocation (Desktop app restart-after-update path). The pattern
  # matches the venv python running the hermes entrypoint — specific enough
  # that diagnostic commands (grep/pkill themselves) don't match it.
  pkill -f '[h]ermes-agent/venv/bin/python3.*hermes gateway' 2>/dev/null || true
  # v0.22+: python embebido ejecutando hermes_cli/main.py directamente
  pkill -f '[h]ermes_cli/main.py gateway run' 2>/dev/null || true
}

# Tras reiniciar WSL el PID del lock puede reutilizarlo otro proceso (p.ej. Chrome headless)
# y Hermes lo toma por un gateway vivo que nunca responde -> exit 75 en bucle.
# v0.22+ guarda ademas un registro de host en gateway-locks/host-gateway.json.
clear_stale_gateway_lock() {
  local lock_dir="${HERMES_GATEWAY_LOCK_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/hermes/gateway-locks}"
  local lock pid cmd
  for lock in "$HOME/.hermes/gateway.lock" "$lock_dir/host-gateway.json"; do
    [[ -f "$lock" ]] || continue
    pid="$(grep -oE '"pid": *[0-9]+' "$lock" | grep -oE '[0-9]+$' || true)"
    cmd="$(tr '\0' ' ' < "/proc/${pid:-0}/cmdline" 2>/dev/null || true)"
    if [[ -z "$pid" || "$cmd" != *hermes* || "$cmd" != *gateway* ]]; then
      rm -f "$lock"
      echo "[hermes] $(basename "$lock") huerfano eliminado (PID ${pid:-?} ya no es un gateway)"
    fi
  done
}

cleanup() {
  if (( CLEANUP_DONE )); then return; fi
  CLEANUP_DONE=1
  echo ""
  echo "[cleanup] Deteniendo Hermes gateway..."
  kill_stale_gateway
  echo "[OK] Hermes gateway detenido"
  if (( TAILSCALE_STARTED )); then
    echo "[cleanup] Deteniendo Tailscale serve (Hermes Mobile/WebUI)..."
    tailscale serve --https=443 off 2>/dev/null || true
    tailscale serve --https=8443 off 2>/dev/null || true
    echo "[OK] Tailscale serve detenido"
  fi
  # Exit 0 so Windows Terminal auto-closes the tab
  exit 0
}
trap cleanup EXIT HUP INT TERM

# ---- Main ----
echo "========================================"
echo "  Hermes Agent Gateway (WSL)"
echo "========================================"
echo "  Modelo: ${USE_MODEL}"
echo "  Browser: ${USE_BROWSER_TOOL}"
echo ""

resolve_hermes_runtime

# Export broker URL for ComfyUI scripts (dynamic Windows host IP)
export OPENCLAW_COMFYUI_LOCAL_BROKER_URL="http://${LLAMA_HOST}:8791"

# Wait for llama-server to be ready (Strata: NO esperar; el gateway arranca aunque Strata falle)
if (( IS_STRATA )); then
  echo "[strata] No se espera a Strata: el gateway arranca ya (Strata carga en segundo plano)"
else
  wait_for_llama_server || true
fi

echo ""

# Sync context_length in config.yaml based on model
STRATA_PROFILE_FILE="/mnt/e/Workspace/Openclaw/strata-nvfp4/strata-nvfp4/config/strata-profile.txt"
ACTIVE_STRATA_PROFILE="normal"
if [[ -f "$STRATA_PROFILE_FILE" ]]; then
  ACTIVE_STRATA_PROFILE="$(head -n1 "$STRATA_PROFILE_FILE" 2>/dev/null | tr -d '\r' | xargs)"
fi
case "${USE_MODEL}" in
  qwen38_flashnext_nvfp4)
    if [[ "$ACTIVE_STRATA_PROFILE" == "basalt"* ]];then
      CTX_LEN=524288
    else
      CTX_LEN=262144
    fi
    ;;
  *) CTX_LEN=262144 ;;
esac
# 2026-12-09 (Cocobot): hardening por perfil — el engine basalt* marca su propio ctx
# (basalt-mxfp8 = trial 1M + KV nvfp4 vivo desde 09/12; resto basalt* = 512K int8).
# Corre tras el case de USE_MODEL para que una invocación manual sin env no lo pise.
case "$ACTIVE_STRATA_PROFILE" in
  basalt-mxfp8) CTX_LEN=1048576 ;;
  basalt-nemo)  CTX_LEN=786432 ;;   # 2026-12-23: Mistral 5 Nano (Basalt 0.11.0, max-context 768K)
  basalt*)      CTX_LEN=524288 ;;
  muse)         CTX_LEN=1048576 ;;  # Muse Glimmer (llama.cpp -c 1048576, pool KV unificado)
esac
HERMES_CONFIG="$HOME/.hermes/config.yaml"
if [[ -f "$HERMES_CONFIG" ]]; then
  if (( IS_STRATA )); then
    sync_strata_api_key || true
    switch_llm_backend strata
  else
    switch_llm_backend llama-server
  fi
  sed -i "s/  context_length: .*/  context_length: ${CTX_LEN}/" "$HERMES_CONFIG"
  echo "[config] context_length actualizado a ${CTX_LEN}"
  case "${USE_MODEL}" in
    qwen38_flashnext_nvfp4)
      if [[ "$ACTIVE_STRATA_PROFILE" == "basalt-nemo" ]];then
        MODEL_ALIAS="nemochonk-nano"   # 2026-12-18: Mistral 5 Nano
      elif [[ "$ACTIVE_STRATA_PROFILE" == "basalt"* ]];then
        MODEL_ALIAS="qwen4-35b"
      elif [[ "$ACTIVE_STRATA_PROFILE" == "muse" ]];then
        MODEL_ALIAS="muse-glimmer-1.5"
      else
        MODEL_ALIAS="qwen3.8-flash-next-nvfp4"
      fi
      ;;
    *) MODEL_ALIAS="qwen3.8-flash-next-nvfp4" ;;
  esac
  if grep -q '^model:' "$HERMES_CONFIG"; then
    sed -i "0,/^  default: .*/s//  default: ${MODEL_ALIAS}/" "$HERMES_CONFIG"
    echo "[config] model.default=${MODEL_ALIAS}"
  fi
  if [[ "${USE_MODEL}" == "qwen38_flashnext_nvfp4" ]]; then
    TARGET_MODEL="${MODEL_ALIAS}" TARGET_CTX="${CTX_LEN}" python3 - "$HERMES_CONFIG" <<'PY' || true
import os, sys, yaml
p = sys.argv[1]
target = os.environ["TARGET_MODEL"]
# 2026-12-18 (Cocobot): todos los alias que pueden servir :8097 (antes solo el par qwen4/flash-next:
# al volver de nemochonk-nano los auxiliares se quedaban con el nombre de Nano)
KNOWN = {"qwen4-35b", "qwen3.8-flash-next-nvfp4", "nemochonk-nano", "muse-glimmer-1.5"}
others = KNOWN - {target}
try:
    target_ctx = int(os.environ.get("TARGET_CTX") or 0)
except ValueError:
    target_ctx = 0
model_entry = {"supports_vision": True}
if target_ctx > 0:
    model_entry["context_length"] = target_ctx
with open(p, encoding="utf-8") as f:
    raw = f.read()
data = yaml.safe_load(raw) or {}
changed = False
for cp in (data.get("custom_providers") or []):
    if isinstance(cp, dict) and cp.get("name") == "strata":
        if cp.get("models") != [target]:
            cp["models"] = [target]
            changed = True
    elif isinstance(cp, dict) and cp.get("name") == "llama-server":
        if list((cp.get("models") or {}).keys()) != [target]:
            cp["models"] = {target: {}}
            changed = True
prov_strata = (data.get("providers") or {}).get("strata")
if isinstance(prov_strata, dict) and prov_strata.get("models") != {target: model_entry}:
    prov_strata["models"] = {target: model_entry}
    changed = True
for sec_name in ("auxiliary", "auxiliary_models"):
    sec = data.get(sec_name)
    if isinstance(sec, dict):
        for k, v in sec.items():
            if isinstance(v, dict) and v.get("provider") == "custom:strata" and v.get("model") in others:
                v["model"] = target
                changed = True
deleg = data.get("delegation")
if isinstance(deleg, dict) and deleg.get("provider") == "custom:strata" and deleg.get("model") in others:
    deleg["model"] = target
    changed = True
if changed:
    with open(p, "w", encoding="utf-8") as f:
        yaml.safe_dump(data, f, sort_keys=False, allow_unicode=True)
    print(f"[config] custom_providers/auxiliary -> {target}")
PY
  fi
  if grep -q '^compression:' "$HERMES_CONFIG"; then
    sed -i "s/  protect_last_n: .*/  protect_last_n: 10/" "$HERMES_CONFIG"
    echo "[config] compression: protect_last_n=10"
  fi
fi

echo "[hermes] Arrancando Hermes gateway..."
echo "  Config: ~/.hermes/config.yaml"
echo "  .env:   ~/.hermes/.env"
echo ""

# Make tool/provider keys from ~/.hermes/.env visible to the gateway process.
# Hermes usually loads this file itself, but exporting it here avoids surprises
# when web providers rely on os.environ at tool registration time.
if [[ -f "$HOME/.hermes/.env" ]]; then
  set -a
  # Disable -u while sourcing: dotenv values can contain a literal $ (e.g. a
  # scrypt$... password hash), which bash would otherwise treat as an unbound
  # variable under set -u and abort the whole gateway startup. Values with $
  # should be single-quoted in .env; this guard just avoids crashing if one
  # slips through unquoted.
  set +u
  # shellcheck disable=SC1091
  source "$HOME/.hermes/.env"
  set -u
  set +a
fi
load_copilot_work_account
if [[ -n "${BRAVE_SEARCH_API_KEY:-}" ]]; then
  echo "[web] Brave Search: BRAVE_SEARCH_API_KEY cargada"
else
  echo "[web] Brave Search: BRAVE_SEARCH_API_KEY no encontrada"
fi
if [[ -n "${FIRECRAWL_API_KEY:-}" || -n "${FIRECRAWL_API_URL:-}" ]]; then
  echo "[web] Firecrawl: credenciales cargadas"
else
  echo "[web] Firecrawl: credenciales no encontradas"
fi

# Kill any stale gateway (PID file race prevention)
kill_stale_gateway
rm -f ~/.hermes/gateway.pid 2>/dev/null || true
sleep 0.5
clear_stale_gateway_lock

echo ""

# ---- Tailscale: ruta de la app Hermes Mobile (443 -> webapp del gateway :9120) ----
# Arreglado 2026-12-17: la app móvil conecta por https://<equipo>.<tailnet>.ts.net
# (443, solo tailnet) -> webapp del gateway :9120. La versión anterior solo montaba la
# ruta legacy :8443 -> :8787 y dejaba 443 con el funnel público de Home Assistant :8123
# (puerto muerto) -> la app respondía 502 tras cada reinicio del launcher.
start_tailscale() {
  echo "[tailscale] Iniciando Tailscale (app Hermes Mobile + WebUI)..."
  local i ts_ip

  # Check if tailscaled is already running
  if tailscale status >/dev/null 2>&1; then
    ts_ip="$(tailscale ip -4 2>/dev/null || echo '?')"
    echo "[OK] Tailscale ya conectado (IP: ${ts_ip})"
  else
    echo "  Arrancando tailscaled..."
    sudo mkdir -p /run/tailscale /var/lib/tailscale
    sudo rm -f /run/tailscale/tailscaled.sock
    sudo nohup tailscaled \
      --state=/var/lib/tailscale/tailscaled.state \
      --socket=/run/tailscale/tailscaled.sock \
      </dev/null &>/var/log/tailscaled.log &
    disown

    # Wait for daemon
    for (( i=0; i<15; i++ )); do
      if tailscale status >/dev/null 2>&1; then break; fi
      sleep 1
    done

    if ! tailscale status >/dev/null 2>&1; then
      echo "[!] tailscaled no arranco a tiempo"
      return
    fi

    sudo tailscale up 2>&1 | while IFS= read -r line; do echo "  ${line}"; done
    ts_ip="$(tailscale ip -4 2>/dev/null || echo '?')"
    echo "[OK] Tailscale conectado (IP: ${ts_ip})"
  fi

  # Esperar a que el nodo tenga IP de tailnet: a primer arranque `tailscale up`
  # puede devolverse antes de que el nodo esté registrado, y los handlers de
  # serve aplicados en esa ventana fallan en silencio (la app daría 502).
  for (( i=0; i<30; i++ )); do
    if [[ -n "$(tailscale ip -4 2>/dev/null)" ]]; then break; fi
    sleep 1
  done
  if [[ -z "$(tailscale ip -4 2>/dev/null)" ]]; then
    echo "[!] Sin IP de tailnet — se omite la config de serve (la app móvil no conectará)"
    return
  fi

  # Quitar Funnel público: la app solo necesita acceso tailnet; un 443 público
  # exponiendo el agente no se desea. Limpia además handlers funnel obsoletos
  # de versiones antiguas del script (p.ej. Home Assistant :8123).
  tailscale funnel reset >/dev/null 2>&1 || true

  # Ruta raíz de la app Hermes Mobile: 443 (solo tailnet) -> webapp :9120.
  # El gateway enlaza :9120 justo después de esta función; hasta entonces la
  # URL responde 502 (normal durante el arranque).
  tailscale serve --bg --https=443 http://127.0.0.1:9120 2>&1 | sed 's/^/  /' || true
  # Ruta legacy Open WebUI (solo responde si start-hermes-webui.sh corre en :8787)
  tailscale serve --bg --https=8443 http://127.0.0.1:8787 2>&1 | sed 's/^/  /' || true
  TAILSCALE_STARTED=1

  # Verificar que la config quedó aplicada (check estático, no necesita el gateway)
  if tailscale serve status --json 2>/dev/null | grep -q '127.0.0.1:9120'; then
    local ts_dns
    ts_dns="$(tailscale status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)"
    echo "[OK] Hermes Mobile: https://${ts_dns:-<equipo>.<tailnet>.ts.net}/ -> 127.0.0.1:9120 (solo tailnet)"
  else
    echo "[!] Aviso: el handler 443 no apunta a :9120 — revisar con 'tailscale serve status --json'"
  fi
  echo ""
}

if [[ "${USE_TAILSCALE}" == "on" ]]; then
  start_tailscale
else
  echo "[tailscale] Desactivado (USE_TAILSCALE=off)"
  echo ""
fi

# Start the Hermes gateway (foreground — manages Telegram, WhatsApp, cron, etc.)
# -vv = DEBUG verbosity: muestra tools llamadas, reasoning, contexto, errores detallados
# -v = INFO verbosity: solo eventos principales
# Sin flag = modo display box (poco informativo)
GATEWAY_VERBOSE="${GATEWAY_VERBOSE:-vv}"  # vv=DEBUG, v=INFO, vacío=silencioso

# Restart loop keeps the gateway in this tab across planned reloads:
#   - exit 0   → planned clean stop/reload, restart
#   - exit 75  → explicit restart request (hermes gateway restart)
#   - exit 1+  → failure or external stop (hermes gateway stop), restart it
#   - SIGHUP/SIGINT/SIGTERM to this launcher → handled by trap, don't restart
# Rapid-crash protection: if gateway crashes 5 times within 30s, stop looping.
CRASH_COUNT=0
MAX_RAPID_CRASHES=5
RAPID_CRASH_WINDOW=30
LAST_START=0

while true; do
  LAST_START=$(date +%s)

  # Capture exit code without triggering set -e
  exit_code=0
  if [[ -n "${GATEWAY_VERBOSE}" ]]; then
    "${HERMES_BIN}" gateway run -${GATEWAY_VERBOSE} || exit_code=$?
  else
    "${HERMES_BIN}" gateway || exit_code=$?
  fi

  # Rapid-restart detection also covers repeated clean reloads.
  now=$(date +%s)
  runtime=$(( now - LAST_START ))
  if (( runtime < RAPID_CRASH_WINDOW )); then
    CRASH_COUNT=$(( CRASH_COUNT + 1 ))
  else
    CRASH_COUNT=1  # reset — it ran long enough, this is a fresh failure
  fi

  if (( CRASH_COUNT >= MAX_RAPID_CRASHES )); then
    echo "[hermes] Gateway crasheó ${CRASH_COUNT} veces en menos de ${RAPID_CRASH_WINDOW}s. Abortando."
    break
  fi

  if [[ ${exit_code} -eq 0 ]]; then
    echo ""
    echo "[hermes] Gateway terminó limpiamente para recargar (exit code 0). Reiniciando en 2s..."
  elif [[ ${exit_code} -eq 75 ]]; then
    echo ""
    echo "[hermes] Gateway solicitó reinicio (exit code 75). Reiniciando en 2s..."
  else
    echo ""
    echo "[hermes] Gateway terminó con exit code ${exit_code}. Reiniciando en 3s... (intento ${CRASH_COUNT}/${MAX_RAPID_CRASHES})"
  fi

  # Clean up stale PID before restarting
  kill_stale_gateway
  rm -f ~/.hermes/gateway.pid 2>/dev/null || true
  clear_stale_gateway_lock

  if [[ ${exit_code} -eq 0 || ${exit_code} -eq 75 ]]; then
    sleep 2
  else
    sleep 3
  fi
done

# El gateway salio del bucle (parada limpia o demasiados crashes). Mantener la
# pestana abierta para poder leer el motivo antes de que el trap EXIT la cierre.
echo ""
echo "[launcher] El gateway se detuvo. Pulsa Enter para cerrar esta pestana..."
read -r _ || true
