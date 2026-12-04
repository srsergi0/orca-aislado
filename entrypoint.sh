#!/usr/bin/env bash
#
# Entrypoint del contenedor de orca-aislado (adaptado de Orca-Headless, MIT).
#
#   * traduce las variables ORCA_* a argumentos de `orca serve`;
#   * hace explícito el puerto anunciado, para que publicar en el host un puerto
#     distinto del interno no produzca una URL de emparejamiento inalcanzable;
#   * rechaza configuraciones imposibles (dirección de emparejamiento comodín);
#   * duplica stdout/stderr en un fichero que leen el healthcheck y
#     orca-pairing-url;
#   * hace exec del servidor para que reciba las señales directamente.

set -euo pipefail

ORCA_APP_DIR="${ORCA_APP_DIR:-/opt/orca/app}"
ORCA_LAUNCHER="${ORCA_APP_DIR}/AppRun"
ORCA_LOG_FILE="${ORCA_LOG_FILE:-/tmp/orca-serve.log}"
ORCA_PORT="${ORCA_PORT:-6768}"
# Puerto publicado en el host (solo se usa para construir la URL anunciada).
ORCA_HOST_PORT="${ORCA_HOST_PORT:-$ORCA_PORT}"
ORCA_PAIRING_ADDRESS="${ORCA_PAIRING_ADDRESS:-127.0.0.1}"
ORCA_JSON="${ORCA_JSON:-true}"
ORCA_NO_SANDBOX="${ORCA_NO_SANDBOX:-true}"

log() { printf '[entrypoint] %s\n' "$*" >&2; }
fail() { printf '[entrypoint] FATAL: %s\n' "$*" >&2; exit 1; }

# --- comprobaciones --------------------------------------------------------

[ -x "$ORCA_LAUNCHER" ] || fail "no se encuentra el lanzador de Orca: ${ORCA_LAUNCHER}"

# Si el home no es escribible, Orca muere dentro de Electron con "Failed to get
# 'userData' path" (exit 132), que no menciona permisos. Mejor parar aquí.
orca_home="${HOME:-/home/orca}"
if [ ! -d "$orca_home" ] || [ ! -x "$orca_home" ] || [ ! -w "$orca_home" ]; then
  owner="$(stat -c '%u:%g %a' "$orca_home" 2>/dev/null || echo '?')"
  fail "'${orca_home}' no es usable por uid $(id -u) (dueño/modo: ${owner}).
       Suele pasar al cambiar el uid de un volumen ya existente o al montar una
       ruta del host que no existía (Docker la crea como root). Arregla el dueño
       (chown -R $(id -u):$(id -g)) o recrea el volumen."
fi

for pair in "ORCA_PORT:${ORCA_PORT}" "ORCA_HOST_PORT:${ORCA_HOST_PORT}"; do
  name="${pair%%:*}"; value="${pair#*:}"
  case "$value" in ''|*[!0-9]*) fail "${name} debe ser numérico (vale '${value}')" ;; esac
  { [ "$value" -ge 1 ] && [ "$value" -le 65535 ]; } || fail "${name} fuera de rango (${value})"
done

# Raíz de solo lectura: lo que necesite escribir tiene que estar en /tmp
# (tmpfs) o en el home (volumen).
if [ ! -w /tmp ]; then
  fail "/tmp no es escribible. Con read_only: true hace falta un tmpfs en /tmp."
fi

# La dirección anunciada a los clientes; no cambia dónde escucha Orca.
case "$ORCA_PAIRING_ADDRESS" in
  ''|'*'|'0.0.0.0'|'::')
    fail "ORCA_PAIRING_ADDRESS='${ORCA_PAIRING_ADDRESS}' no se puede anunciar.
       Pon la dirección con la que el cliente llega a este host: IP de
       Tailscale/VPN, nombre DNS o la URL completa de un proxy con TLS." ;;
  127.0.0.1|localhost|'::1')
    log "AVISO: ORCA_PAIRING_ADDRESS es '${ORCA_PAIRING_ADDRESS}'. La URL de"
    log "       emparejamiento solo servirá desde este mismo host (o un túnel SSH)." ;;
esac

# Orca combina la dirección anunciada con el puerto en el que escucha DENTRO del
# contenedor si la dirección no trae puerto. Se añade el puerto del host.
# Orden importante: los patrones IPv6 van antes que el genérico host:puerto.
case "$ORCA_PAIRING_ADDRESS" in
  *://*)   : ;;
  \[*\]:*) : ;;
  \[*\]*)  ORCA_PAIRING_ADDRESS="${ORCA_PAIRING_ADDRESS}:${ORCA_HOST_PORT}" ;;
  *:*:*)   : ;;
  *:*)     : ;;
  *)       ORCA_PAIRING_ADDRESS="${ORCA_PAIRING_ADDRESS}:${ORCA_HOST_PORT}" ;;
esac

for dir in "${orca_home}/.config" "${orca_home}/orca/workspaces" "${orca_home}/projects"; do
  if [ -d "$dir" ] && [ ! -w "$dir" ]; then
    log "AVISO: '${dir}' existe pero uid $(id -u) no puede escribir en él."
  fi
done

# --- comando ---------------------------------------------------------------

# Los switches de Chromium van antes del subcomando `serve`.
args=()
[ "$ORCA_NO_SANDBOX" = "true" ] && args+=(--no-sandbox)
args+=(serve --port "$ORCA_PORT" --pairing-address "$ORCA_PAIRING_ADDRESS")
[ "$ORCA_JSON" = "true" ] && args+=(--json)
if [ -n "${ORCA_EXTRA_ARGS:-}" ]; then
  # shellcheck disable=SC2206  # partición por palabras deliberada
  args+=(${ORCA_EXTRA_ARGS})
fi

# --- duplicar la salida a un fichero que lee el healthcheck -----------------

: >"$ORCA_LOG_FILE" 2>/dev/null || fail "no se puede escribir ${ORCA_LOG_FILE}"
exec > >(tee -a "$ORCA_LOG_FILE")
exec 2> >(tee -a "$ORCA_LOG_FILE" >&2)

log "arrancando Orca $(cat /opt/orca/VERSION 2>/dev/null || echo '?')"
log "  puerto interno    : ${ORCA_PORT}"
log "  puerto publicado  : ${ORCA_HOST_PORT}"
log "  dirección anunciada: ${ORCA_PAIRING_ADDRESS}"
if [ "$ORCA_NO_SANDBOX" = "true" ]; then
  log "  sandbox Chromium  : desactivado (--no-sandbox); el aislamiento es el del contenedor"
fi
log "  Chromium imprime algunos errores de D-Bus/keyring esperables e inofensivos."
log "  Para ver el código de emparejamiento: orca-pairing-url (o 'make pair')."

exec "$ORCA_LAUNCHER" "${args[@]}"
