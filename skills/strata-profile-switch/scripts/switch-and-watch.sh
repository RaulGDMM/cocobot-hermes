#!/usr/bin/env bash
# switch-and-watch.sh <normal|uncensored|basalt|basalt-mxfp8|basalt-uncensored|basalt-mxfp8-uncensored> [sleep_s=30]
# Conmuta de perfil COMPLETA sin cortar el turno, con broker auto-servicio (v3, 16/11/2026):
#   0) duerme (el turno cierra antes de tocar nada)
#   1) asegura el broker: UNICA fuente de verdad = GET /health al broker EN 127.0.0.1 con
#      curl.exe de Windows. RC=0 vivo; RC=7 (connection refused, loopback) = muerto seguro ->
#      schtasks /Run y espera <=300s; RC ambiguo (22/28) = no lanzar 2a instancia, solo esperar.
#   2) escribe el perfil en strata-profile.txt (mismo idioma que strata-profile.sh)
#   3) UN POST gpu-exec via curl.exe; arbitro anti-cascada = log del broker
#   4) vela el relevo (offset log: 'Starting Strata server' -> 'loaded and healthy') + /health
#   5) status final (strata-profile.sh status)
# Lanzar SIEMPRE: terminal(command="bash <esta-ruta>/switch-and-watch.sh <perfil>", background=true, notify=true)
# Interop Windows: .cmd auxiliares CRLF en C:\Users\Public que vuelcan TODO a ficheros (en
# background el stdout de exe de Windows no se captura; y WIN-stdout no lo ve powershell).
# REGLAS batch aprendidas hoy: (a) un % suelto dentro de un .cmd rompe la linea (curl se queda
# sin URL) -> prohibido % suelto; el exit code se pasa con 'echo RC=%ERRORLEVEL%> fichero'
# (pareja legitima). (b) la tarea "Cocobot ComfyUI Broker" queda en 'Listo' incluso con el
# broker vivo (lanza consola separada y termina) -> NUNCA usar su Estado como sena de vida.
# Sin claves inline (el broker no pide auth; el hook de secrets romperia el parse).
set -u
PROFILE="${1:-}"; SLEEP_S="${2:-30}"
case "$PROFILE" in normal|uncensored|basalt|basalt-mxfp8|basalt-uncensored|basalt-mxfp8-uncensored) ;; *) echo "uso: $0 <normal|uncensored|basalt|basalt-mxfp8|basalt-uncensored|basalt-mxfp8-uncensored> [sleep_s]"; exit 2 ;; esac
HERE="$(cd "$(dirname "$0")" && pwd)"
LOG=/mnt/e/Workspace/Hermes/comfyui-broker.log
HF=http://172.23.176.1:8097/health
PF=/mnt/e/Workspace/Openclaw/strata-nvfp4/strata-nvfp4/config/strata-profile.txt
PUBW=/mnt/c/Users/Public
CMD=/mnt/c/Windows/System32/cmd.exe

# --- helpers .cmd (CRLF puro, ASCII sin BOM, sin % suelto) ---
printf '%s\r\n' '@echo off' \
  'schtasks /Query /TN "Cocobot ComfyUI Broker" /FO LIST > C:\Users\Public\cocobot-broker-q.txt 2>&1' \
  'curl.exe -s -f -m 5 -o C:\Users\Public\cocobot-broker-h.txt http://127.0.0.1:8791/health' \
  'echo RC=%ERRORLEVEL% > C:\Users\Public\cocobot-broker-hc.txt' \
  > "$PUBW/cocobot-broker-probe.cmd"
printf '%s\r\n' '@echo off' \
  'schtasks /Run /TN "Cocobot ComfyUI Broker" > C:\Users\Public\cocobot-broker-run.txt 2>&1' \
  > "$PUBW/cocobot-broker-run.cmd"
printf '%s\r\n' '@echo off' \
  'curl.exe -s -f -m 30 -X POST http://127.0.0.1:8791/v1/gpu-exec -H "Content-Type: application/json" --data-binary @C:\Users\Public\cocobot-gpuexec.json -o C:\Users\Public\cocobot-gpuexec-res.txt' \
  'echo RC=%ERRORLEVEL% > C:\Users\Public\cocobot-gpuexec-code.txt' \
  > "$PUBW/cocobot-gpu-exec.cmd"

readrc() { grep -aoE 'RC=[0-9]+' "$1" 2>/dev/null | tail -1 | cut -d= -f2; }  # vacio si no hay fichero

probe() {  # sets RC_HEALTH (codigo curl del GET /health) y TASK_ESTADO (informativo)
  rm -f "$PUBW/cocobot-broker-hc.txt"
  "$CMD" /c 'C:\Users\Public\cocobot-broker-probe.cmd' >/dev/null 2>&1
  RC_HEALTH=$(readrc "$PUBW/cocobot-broker-hc.txt"); RC_HEALTH=${RC_HEALTH:-000}
  TASK_ESTADO=$(tr -d '\r' < "$PUBW/cocobot-broker-q.txt" 2>/dev/null | grep -aiE '^(Estado|Status):' | head -1 | sed 's/^[^:]*:[[:space:]]*//')
}
alive() { [ "$RC_HEALTH" = "0" ] && [ -s "$PUBW/cocobot-broker-h.txt" ]; }
dead_sure() { [ "$RC_HEALTH" = "7" ] || [ "$RC_HEALTH" = "000" ]; }

echo "[$(date +%T)] start; duermo ${SLEEP_S}s (el turno cierra antes del POST)"
sleep "$SLEEP_S"

# --- 1) asegurar broker ---
probe
echo "[$(date +%T)] broker: curl_rc=$RC_HEALTH (estado tarea: ${TASK_ESTADO:-?} — solo informativo)"
if alive; then
  echo "[$(date +%T)] broker vivo"
else
  if dead_sure; then
    echo "[$(date +%T)] broker MUERTO (rc=$RC_HEALTH) -> schtasks /Run"
    "$CMD" /c 'C:\Users\Public\cocobot-broker-run.cmd' >/dev/null 2>&1
  else
    echo "[$(date +%T)] rc=$RC_HEALTH ambiguo (¿broker ocupado?): NO lanzo 2a instancia; espero"
  fi
  DEADLINE=$((SECONDS + 300))
  while [ $SECONDS -lt $DEADLINE ]; do
    sleep 10; probe
    if alive; then echo "[$(date +%T)] broker vivo (rc=0)"; break; fi
  done
  if ! alive; then
    echo "[$(date +%T)] FAIL: broker sin /health_OK en 300s (ultimo rc=$RC_HEALTH). Perfil NO escrito; el motor sigue igual."
    echo "RESULT: BROKER_DOWN"; exit 1
  fi
fi

# --- 2) escribir perfil ---
if [ -s "$PF" ]; then sed -i "1s/.*/$PROFILE\r/" "$PF"; else printf '%s\r\n' "$PROFILE" > "$PF"; fi
echo "[$(date +%T)] perfil -> $PROFILE"

# --- 3) UN POST gpu-exec (arbitro anti-cascada: el log del broker) ---
printf '%s' '{"command":["cmd","/c","exit","0"],"async":true,"needs_gpu":true,"timeout_seconds":60}' > "$PUBW/cocobot-gpuexec.json"
OFF=$(stat -c %s "$LOG" 2>/dev/null || echo 0)
ACCEPTED=0
for try in 1 2 3; do
  rm -f "$PUBW/cocobot-gpuexec-code.txt"
  "$CMD" /c 'C:\Users\Public\cocobot-gpu-exec.cmd' >/dev/null 2>&1
  RC=$(readrc "$PUBW/cocobot-gpuexec-code.txt"); RC=${RC:-000}
  echo "[$(date +%T)] POST intento $try -> curl_rc=$RC res=$(head -c 120 "$PUBW/cocobot-gpuexec-res.txt" 2>/dev/null)"
  [ "$RC" = "0" ] && { ACCEPTED=1; break; }
  sleep 5
  if tail -c +$((OFF + 1)) "$LOG" 2>/dev/null | grep -aqE 'gpu-exec (batch:|[0-9a-f-]+: running)'; then
    echo "[$(date +%T)] job visto en log del broker pese a rc=$RC: NO re-POSTEAR (anti-cascada)"
    ACCEPTED=1; break
  fi
done
if [ "$ACCEPTED" -ne 1 ]; then
  echo "[$(date +%T)] FAIL: gpu-exec no aceptado tras 3 intentos. Perfil ya en disco: el proximo gpu-exec real usara $PROFILE."
  echo "RESULT: NOT_QUEUED"; exit 1
fi
echo "[$(date +%T)] gpu-exec aceptado. Vigilando relevo (offset=$OFF)..."

# --- 4) vela del relevo ---
DEADLINE=$((SECONDS + 600)); STARTED=0
while [ $SECONDS -lt $DEADLINE ]; do
  sleep 10
  if [ "$STARTED" -eq 0 ]; then
    if tail -c +$((OFF + 1)) "$LOG" 2>/dev/null | grep -aq 'Starting Strata server'; then
      STARTED=1; echo "[$(date +%T)] ancla de arranque vista"
    fi
  fi
  if tail -c +$((OFF + 1)) "$LOG" 2>/dev/null | grep -aq 'loaded and healthy'; then
    echo "[$(date +%T)] marcador 'loaded and healthy' visto"; break
  fi
done

# --- 5) veredicto ---
H=$(curl -s -m 5 "$HF")
echo "[$(date +%T)] health: ${H}"
echo "[$(date +%T)] status final:"
bash "$HERE/strata-profile.sh" status
if echo "$H" | grep -q '"loaded": *true'; then
  echo "RESULT: OK"; exit 0
else
  echo "RESULT: PENDING/TIMEOUT (no es veredicto; confirmar con status)"
  echo "Para basalt: mirar ademas E:\\Workspace\\Openclaw\\basalt\\serve.log"
  exit 2
fi
