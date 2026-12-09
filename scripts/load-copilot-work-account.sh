#!/usr/bin/env bash

load_copilot_work_account() {
  local gh_config_dir="${HERMES_COPILOT_GH_CONFIG_DIR:-$HOME/.config/gh-work}"
  local expected_login="rgarciademarina"
  local token="" login=""

  # 09/11/2026: NUNCA se respeta un token Copilot/GitHub heredado del entorno
  # del lanzador. Una ventana que exportaba un PAT PERSONAL como
  # COPILOT_GITHUB_TOKEN/GH_TOKEN/GITHUB_TOKEN hacia que el plugin ignorase el
  # login device de la cuenta de trabajo: exchange 404 -> degradacion a raw ->
  # los modelos enterprise (p. ej. Claude Opus 5.5) desaparecian del selector.
  # El token se deriva siempre del perfil gh-work y se verifica la identidad.
  unset COPILOT_GITHUB_TOKEN GH_TOKEN GITHUB_TOKEN

  if ! command -v gh >/dev/null 2>&1; then
    echo "[copilot] Aviso: gh no esta instalado; no se pudo cargar la cuenta de trabajo"
    return 0
  fi

  token="$(GH_CONFIG_DIR="$gh_config_dir" gh auth token --hostname github.com 2>/dev/null || true)"
  if [[ -z "$token" ]]; then
    echo "[copilot] Aviso: la cuenta de trabajo no esta autenticada en $gh_config_dir (el plugin usara el login device del pool si existe)"
    return 0
  fi

  login="$(GH_CONFIG_DIR="$gh_config_dir" gh api user --jq .login 2>/dev/null || true)"
  if [[ "${login,,}" != "$expected_login" ]]; then
    echo "[copilot] AVISO: el perfil gh-work es '${login:-desconocido}', no '$expected_login'; nada exportado"
    return 0
  fi

  # El perfil gh-work guarda un PAT clasico (ghp_*) para git/Inditex: la API
  # Copilot RECHAZA ghp_* (exchange 404 -> degradacion raw -> sin modelos
  # enterprise). No se exporta nada: el plugin usara el login device del pool
  # de Hermes (rgarciademarina, asiento business), que si canjea.
  echo "[copilot] gh-work verificado ($expected_login); Copilot usara el login device del pool"
}

check_copilot_work_account() {
  local response_file=""
  local status=""
  local check_token=""

  # Con el loader actual nada se exporta: la credencial viva de Copilot es el
  # login device del pool de Hermes, que es la que hay que comprobar.
  load_copilot_work_account >/dev/null
  check_token="$(python3 -c 'import json;print(json.load(open("/root/.hermes/auth.json"))["credential_pool"]["copilot"][0].get("access_token",""))' 2>/dev/null || true)"
  if [[ -z "$check_token" ]]; then
    echo "[!] No hay login device de copilot en auth.json (hermes auth add copilot)"
    return 1
  fi
  response_file="$(mktemp)"
  trap 'rm -f "$response_file"' RETURN
  status="$(curl -sS -o "$response_file" -w '%{http_code}' \
    -H "Authorization: token $check_token" \
    -H "User-Agent: GitHubCopilotChat/0.26.7" \
    -H "Editor-Version: vscode/1.104.1" \
    -H "Accept: application/json" \
    https://api.github.com/copilot_internal/v2/token)"

  if [[ "$status" == "200" ]]; then
    echo "[OK] La cuenta de trabajo tiene acceso a GitHub Copilot"
    return 0
  fi

  echo "[!] GitHub Copilot rechazo la cuenta de trabajo (HTTP $status)"
  python3 -c 'import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
    print(data.get("message") or data.get("error") or data.get("error_description") or "Sin detalle")
except Exception:
  text = open(sys.argv[1], encoding="utf-8", errors="replace").read(500).strip()
  print(text or "Respuesta vacia")' "$response_file"
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if [[ -f "$HOME/.hermes/.env" ]]; then
    set -a
    set +u
    # shellcheck disable=SC1091
    source "$HOME/.hermes/.env"
    set -u
    set +a
  fi
  if [[ "${1:-}" == "--check-api" ]]; then
    check_copilot_work_account
  else
    load_copilot_work_account
    exit 0
  fi
fi