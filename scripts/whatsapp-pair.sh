#!/usr/bin/env bash
#
# whatsapp-pair — vincula WhatsApp desde una terminal (de Orca o docker exec).
#
#   whatsapp-pair             # QR en la terminal
#   whatsapp-pair 34600111222 # código de 8 dígitos para ese número
#
# Arranca el bridge en primer plano en modo emparejamiento. Si el MCP ya había
# lanzado un bridge en segundo plano, lo para antes (no pueden convivir: usan el
# mismo store). Tras vincular, Ctrl+C: el MCP vuelve a arrancarlo cuando haga
# falta. La sesión queda en /home/orca/.local/share/whatsapp-mcp/store.

set -euo pipefail

bridge_dir=/opt/whatsapp-mcp/whatsapp-bridge
store=/home/orca/.local/share/whatsapp-mcp/store

case "${1:-}" in
  -h|--help)
    sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'
    exit 0 ;;
  ''|--qr) export PAIR_QR=1 ;;
  *[!0-9+]*) echo "uso: whatsapp-pair [--qr | TELÉFONO en formato internacional, p. ej. 34600111222]" >&2; exit 2 ;;
  *) export PAIR_PHONE="${1#+}" ;;
esac

[ -x "${bridge_dir}/whatsapp-bridge" ] || { echo "whatsapp-mcp no está instalado en esta imagen" >&2; exit 1; }

umask 077
mkdir -p "$store"

# ¿Hay un bridge en marcha? Se le pide que pare por su API local.
if [ -s "${store}/api-port" ] && [ -s "${store}/api-token" ]; then
  port="$(tr -dc '0-9' <"${store}/api-port")"
  token="$(tr -d '[:space:]' <"${store}/api-token")"
  api="http://127.0.0.1:${port}/api/action"
  auth="Authorization: Bearer ${token}"
  if curl -fsS -m 2 -H "$auth" -H 'Content-Type: application/json' \
       -d '{"action":"get_session_status"}' "$api" >/dev/null 2>&1; then
    echo "Parando el bridge que había lanzado el MCP..."
    curl -fsS -m 3 -H "$auth" -H 'Content-Type: application/json' \
      -d '{"action":"shutdown"}' "$api" >/dev/null 2>&1 || true
    for _ in $(seq 1 25); do
      curl -fsS -m 1 -H "$auth" -H 'Content-Type: application/json' \
        -d '{"action":"get_session_status"}' "$api" >/dev/null 2>&1 || break
      sleep 0.2
    done
  fi
fi

if [ -n "${PAIR_PHONE:-}" ]; then
  echo "WhatsApp → Dispositivos vinculados → Vincular un dispositivo → Vincular con el número de teléfono."
else
  echo "WhatsApp → Dispositivos vinculados → Vincular un dispositivo, y escanea el QR."
fi
echo "Si la sesión ya estaba vinculada, el bridge solo se conecta. Ctrl+C para salir."
echo

# El bridge usa rutas relativas (store/...): tiene que correr desde su carpeta.
cd "$bridge_dir"
exec ./whatsapp-bridge
