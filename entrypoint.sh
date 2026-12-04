#!/usr/bin/env bash
#
# Entrypoint del contenedor de orca-aislado (adaptado de Orca-Headless, MIT).
# Arranca el servidor Node de Orca (orcad) con `orca-ide serve`.
#
#   * traduce las variables ORCA_* a argumentos de `orca serve`;
#   * hace explícito el puerto anunciado, para que publicar en el host un puerto
#     distinto del interno no produzca una URL de emparejamiento inalcanzable;
#   * rechaza configuraciones imposibles (dirección de emparejamiento comodín);
#   * duplica stdout/stderr en un fichero que leen el healthcheck y
#     orca-pairing-url;
#   * hace exec del servidor para que reciba las señales directamente.

set -euo pipefail

ORCA_SERVER_DIR="${ORCA_SERVER_DIR:-/opt/orca-server}"
ORCA_LAUNCHER="${ORCA_SERVER_DIR}/bin/orca-ide"
ORCA_LOG_FILE="${ORCA_LOG_FILE:-/tmp/orca-serve.log}"
ORCA_PORT="${ORCA_PORT:-6768}"
# Puerto publicado en el host (solo se usa para construir la URL anunciada).
ORCA_HOST_PORT="${ORCA_HOST_PORT:-$ORCA_PORT}"
ORCA_PAIRING_ADDRESS="${ORCA_PAIRING_ADDRESS:-127.0.0.1}"
ORCA_JSON="${ORCA_JSON:-true}"
# Solo orcad: sin Electron no hay nada a lo que caer.
export ORCA_SERVE_RUNTIME=orcad

log() { printf '[entrypoint] %s\n' "$*" >&2; }
fail() { printf '[entrypoint] FATAL: %s\n' "$*" >&2; exit 1; }

# --- comprobaciones --------------------------------------------------------

[ -x "$ORCA_LAUNCHER" ] || fail "no se encuentra el CLI de Orca: ${ORCA_LAUNCHER}"

# Si el home no es escribible, Orca falla más tarde con errores que no mencionan
# permisos. Mejor parar aquí con un mensaje claro.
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

# Sin --bind: dentro del contenedor escucha en todas las interfaces (lo que
# necesita --mobile-pairing); qué IP del host lo expone lo decide `ports:`.
args=(serve --port "$ORCA_PORT" --pairing-address "$ORCA_PAIRING_ADDRESS")
[ "$ORCA_JSON" = "true" ] && args+=(--json)
if [ -n "${ORCA_EXTRA_ARGS:-}" ]; then
  # shellcheck disable=SC2206  # partición por palabras deliberada
  args+=(${ORCA_EXTRA_ARGS})
fi

# --- duplicar la salida a un fichero que lee el healthcheck -----------------

: >"$ORCA_LOG_FILE" 2>/dev/null || fail "no se puede escribir ${ORCA_LOG_FILE}"
exec > >(tee -a "$ORCA_LOG_FILE")
exec 2> >(tee -a "$ORCA_LOG_FILE" >&2)

# --- raíz de ejecución escribible en /tmp ------------------------------------
#
# orcad toma como "install root" el directorio real de su script
# (dirname(realpath(argv[1]))) y ahí sondea con unlink() un fichero
# .orcad-stop-request. Con /opt en solo lectura ese unlink falla con EROFS
# (aunque el fichero no exista) y orcad lo registra como petición de parada
# rechazada. Se monta un espejo en /tmp: enlaces simbólicos a todo lo de la
# imagen salvo los puntos de entrada que deciden ese directorio (el lanzador,
# el CLI y orcad-server.js, ~26 MB), que se copian. Así orcad nunca escribe en
# /opt. Ni el binario de Node ni los módulos nativos se copian: /tmp puede ser
# noexec.
ORCA_RUNTIME_ROOT="${ORCA_RUNTIME_ROOT:-/tmp/orca-server}"
case "$ORCA_RUNTIME_ROOT" in
  /tmp/?*) ;;
  *) fail "ORCA_RUNTIME_ROOT debe estar bajo /tmp (vale '${ORCA_RUNTIME_ROOT}')" ;;
esac

mirror_dir() {  # mirror_dir ORIGEN DESTINO [nombres a copiar...]
  local src="$1" dst="$2" entry name; shift 2
  mkdir -p "$dst"
  for entry in "$src"/* "$src"/.[!.]*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    name="${entry##*/}"
    if [[ " $* " == *" ${name} "* ]]; then
      [ -d "$entry" ] || cp -p "$entry" "${dst}/${name}"
    else
      ln -s "$entry" "${dst}/${name}"
    fi
  done
}

build_runtime_root() {
  local src="$ORCA_SERVER_DIR" dst="$ORCA_RUNTIME_ROOT"
  rm -rf "$dst"
  mkdir -m 0755 "$dst"
  mirror_dir "$src"                 "$dst"                 bin orcad
  mirror_dir "${src}/bin"           "${dst}/bin"           orca-ide
  mirror_dir "${src}/orcad"         "${dst}/orcad"         out orcad-server.js
  mirror_dir "${src}/orcad/out"     "${dst}/orcad/out"     cli package.json
  mirror_dir "${src}/orcad/out/cli" "${dst}/orcad/out/cli" index.js
  if [ ! -f "${dst}/orcad/orcad-server.js" ] || [ ! -f "${dst}/orcad/out/cli/index.js" ]; then
    fail "la estructura de ${src} no es la esperada (¿cambió el paquete de Orca?)"
  fi
}

build_runtime_root

# --- WhatsApp MCP (variante -agents) -----------------------------------------
#
# El código está en /opt/whatsapp-mcp (solo lectura); su estado vive en el
# volumen. La config de Claude Code y Codex también vive en el volumen, así que
# el registro se hace aquí y no en la imagen. Idempotente y sin pisar nada:
#   * si ya hay un servidor MCP con ese nombre (en cualquier ámbito), no se toca;
#   * una vez registrado, se deja una marca y no se vuelve a intentar, así que un
#     `claude mcp remove whatsapp` del usuario se respeta tras reiniciar.
# WHATSAPP_MCP_AUTOREGISTER=false lo desactiva; WHATSAPP_MCP_NAME cambia el nombre.
WHATSAPP_MCP_DATA="${orca_home}/.local/share/whatsapp-mcp"

register_whatsapp_mcp() {
  local agent="$1" name="$2" marker="${WHATSAPP_MCP_DATA}/.registered-$1"
  local -a get add
  [ -e "$marker" ] && return 0
  command -v "$agent" >/dev/null 2>&1 || return 0
  case "$agent" in
    claude) get=(claude mcp get "$name"); add=(claude mcp add -s user "$name" -- /usr/local/bin/whatsapp-mcp) ;;
    codex)  get=(codex mcp get "$name");  add=(codex mcp add "$name" -- /usr/local/bin/whatsapp-mcp) ;;
  esac
  # Desde el home: `claude mcp get` también mira la config del proyecto actual.
  if (cd "$orca_home" && timeout 60 "${get[@]}") >/dev/null 2>&1; then
    log "WhatsApp MCP: '${name}' ya existe en ${agent}; no se modifica"
  elif (cd "$orca_home" && timeout 60 "${add[@]}") >/dev/null 2>&1; then
    log "WhatsApp MCP: registrado en ${agent} como '${name}'"
  else
    log "AVISO: no se pudo registrar WhatsApp MCP en ${agent} (se reintentará al reiniciar)"
    return 0
  fi
  : >"$marker"
}

setup_whatsapp_mcp() {
  [ -x /usr/local/bin/whatsapp-mcp ] && [ -d /opt/whatsapp-mcp ] || return 0
  if ! (umask 077 && mkdir -p "${WHATSAPP_MCP_DATA}/store"); then
    log "AVISO: no se puede crear ${WHATSAPP_MCP_DATA}; WhatsApp MCP no funcionará"
    return 0
  fi
  # El auto-updater de whatsapp-mcp lee la versión instalada de aquí; la manda
  # la imagen (se actualiza cambiando la imagen).
  cp /opt/whatsapp-mcp/IMAGE_VERSION "${WHATSAPP_MCP_DATA}/store/installed-version" 2>/dev/null || true
  log "WhatsApp MCP $(cat /opt/whatsapp-mcp/IMAGE_VERSION 2>/dev/null || echo '?'); datos en ${WHATSAPP_MCP_DATA}"
  [ "${WHATSAPP_MCP_AUTOREGISTER:-true}" = "true" ] || return 0
  local name="${WHATSAPP_MCP_NAME:-whatsapp}"
  register_whatsapp_mcp claude "$name"
  register_whatsapp_mcp codex "$name"
}

setup_whatsapp_mcp

log "arrancando orcad $(cat "${ORCA_SERVER_DIR}/VERSION" 2>/dev/null || echo '?')"
log "  puerto interno    : ${ORCA_PORT}"
log "  puerto publicado  : ${ORCA_HOST_PORT}"
log "  dirección anunciada: ${ORCA_PAIRING_ADDRESS}"
log "  emparejar         : orca-pairing-url, o desde el host 'make pair' / 'make pair MOBILE=1'"

# Con `sh` delante: el lanzador copiado no necesita bit de ejecución en /tmp, y
# como no es un enlace, resuelve su raíz a ORCA_RUNTIME_ROOT.
exec /bin/sh "${ORCA_RUNTIME_ROOT}/bin/orca-ide" "${args[@]}"
