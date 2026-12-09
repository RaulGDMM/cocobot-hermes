#!/usr/bin/env bash
# Arranca start-hermes-wsl.sh de forma 100% detach: propia session, init como
# padre, output a log. Sobrevive al cierre de cualquier terminal/TUI.
# Uso: detach-gateway.sh [USE_MODEL]
set -euo pipefail

MODEL="${1:-qwen38_27b_unsloth_q6k_mtp}"
LOG="/root/.hermes/logs/wsl-launcher.log"
SCRIPT_DIR="/mnt/e/Workspace/Hermes"

# Si ya hay un launcher vivo, no dupliquemos
if pgrep -f 'start-hermes-wsl\.sh' | grep -v "^$$\$" >/dev/null 2>&1; then
  echo "[detach] ya hay un launcher vivo: $(pgrep -f 'start-hermes-wsl\.sh' | tr '\n' ' ')"
  exit 0
fi

setsid env USE_MODEL="$MODEL" bash -c "
  cd '$SCRIPT_DIR'
  exec bash ./start-hermes-wsl.sh >> '$LOG' 2>&1 < /dev/null
" &
echo "[detach] launcher lanzado detached (model=$MODEL, log=$LOG)"
sleep 2
pgrep -af 'start-hermes-wsl\.sh' | head -3
