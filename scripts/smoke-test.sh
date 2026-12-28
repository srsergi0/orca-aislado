#!/usr/bin/env bash
#
# Prueba de humo: arranca la imagen con el compose.yaml real (hardening incluido:
# read_only, cap_drop ALL, no-new-privileges, límites), espera a que el
# healthcheck diga "healthy" y comprueba que el contenedor imprime la URL de
# emparejamiento. Limpia todo lo que crea (contenedor, volumen y red).
#
#   scripts/smoke-test.sh IMAGEN:TAG [--agents]
#
# También comprueba que `orca-ide pair` y `orca-ide pair --mobile` generan enlace.
# --agents comprueba además que claude, codex y gh responden a --version.
# Variables: SMOKE_TIMEOUT (segundos, 240 por defecto); SMOKE_RUNTIME=runsc
# prueba con gVisor (añade compose.gvisor.yaml; runsc instalado en el host).

set -euo pipefail

ref="${1:?uso: $0 IMAGEN:TAG [--agents]}"
check_agents=false
[ "${2:-}" = "--agents" ] && check_agents=true
timeout="${SMOKE_TIMEOUT:-240}"
runtime="${SMOKE_RUNTIME:-runc}"

root="$(cd "$(dirname "$0")/.." && pwd)"
image="${ref%:*}"; tag="${ref##*:}"
[ "$image" != "$ref" ] || { image="$ref"; tag=latest; }

instance="smoke-$$-${RANDOM}"
container="orca-${instance}"
project="orca-${instance}"

# Puerto libre en 127.0.0.1 (nunca 6768, que puede estar en uso).
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"

envfile="$(mktemp)"
cat >"$envfile" <<ENV
ORCA_INSTANCE=${instance}
ORCA_IMAGE=${image}
ORCA_TAG=${tag}
ORCA_BIND_IP=127.0.0.1
ORCA_HOST_PORT=${port}
ORCA_PAIRING_ADDRESS=127.0.0.1
ORCA_MEM_LIMIT=2g
ORCA_CPUS=2
ORCA_PIDS_LIMIT=512
ORCA_RUNTIME=${runtime}
ENV

compose_files=(-f "${root}/compose.yaml")
[ "$runtime" = runsc ] && compose_files+=(-f "${root}/compose.gvisor.yaml")

compose() { docker compose -p "$project" "${compose_files[@]}" --env-file "$envfile" "$@"; }

cleanup() {
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- logs de ${container} ---" >&2
    docker logs "$container" 2>&1 | tail -80 >&2 || true
  fi
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  rm -f "$envfile"
  exit "$status"
}
trap cleanup EXIT

echo "==> arrancando ${ref} como ${container} en 127.0.0.1:${port} (runtime ${runtime})"
compose up -d --pull never

echo "==> esperando healthy (máx. ${timeout}s)"
deadline=$((SECONDS + timeout))
while :; do
  health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container" 2>/dev/null || echo missing)"
  running="$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null || echo false)"
  [ "$health" = healthy ] && break
  [ "$running" = true ] || { echo "FALLO: el contenedor se ha parado" >&2; exit 1; }
  [ "$SECONDS" -lt "$deadline" ] || { echo "FALLO: no llega a healthy (estado: ${health})" >&2; exit 1; }
  sleep 3
done
echo "    healthy en ${SECONDS}s"

echo "==> comprobando hardening efectivo"
docker inspect -f '{{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.SecurityOpt}} {{.Config.User}}' "$container"
[ "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$container")" = true ] || { echo "FALLO: raíz no es read-only" >&2; exit 1; }
[ "$(docker exec "$container" id -u)" = 1000 ] || { echo "FALLO: no corre como uid 1000" >&2; exit 1; }

if [ "$runtime" = runsc ]; then
  echo "==> comprobando gVisor y DNS"
  [ "$(docker inspect -f '{{.HostConfig.Runtime}}' "$container")" = runsc ] || { echo "FALLO: no corre con runsc" >&2; exit 1; }
  docker exec "$container" getent hosts github.com >/dev/null || { echo "FALLO: no resuelve DNS bajo gVisor" >&2; exit 1; }
  echo "    runsc + DNS: OK"
fi

echo "==> comprobando la URL de emparejamiento"
url="$(docker exec "$container" orca-pairing-url --raw)"
case "$url" in
  orca://pair\?code=?*) echo "    ${url:0:40}..." ;;
  *) echo "FALLO: no hay URL de emparejamiento" >&2; exit 1 ;;
esac
# Los logs se capturan enteros antes de buscar: con pipefail, `docker logs | grep -q`
# falla de forma intermitente (grep sale al primer acierto, docker logs recibe
# SIGPIPE y el pipeline devuelve error aunque la URL esté).
logs="$(docker logs "$container" 2>&1)"
[[ "$logs" == *'orca://pair?code='* ]] || { echo "FALLO: la URL no aparece en los logs" >&2; exit 1; }
(exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null || { echo "FALLO: el puerto publicado no responde" >&2; exit 1; }

echo "==> comprobando que orcad no intenta escribir en la imagen"
if [[ "$logs" == *EROFS* || "$logs" == *'refused stop request'* ]]; then
  echo "FALLO: orcad intenta escribir en la raíz de solo lectura" >&2; exit 1
fi
orcad_args="$(docker exec "$container" ps -eo args | grep -E '[o]rcad(-server)?\.js' || true)"
case "$orcad_args" in
  */tmp/orca-server/orcad/orcad.js*|*/tmp/orca-server/orcad/orcad-server.js*) echo "    orcad corre desde /tmp/orca-server" ;;
  *) echo "FALLO: orcad no corre desde /tmp/orca-server: ${orcad_args:-<no encontrado>}" >&2; exit 1 ;;
esac
docker exec "$container" test ! -e /opt/orca-server/orcad/.orcad-stop-request \
  || { echo "FALLO: la imagen trae .orcad-stop-request" >&2; exit 1; }

echo "==> comprobando 'orca-ide pair' (escritorio y --mobile) contra el orcad en marcha"
for mode in "" "--mobile"; do
  out="$(docker exec "$container" orca-ide pair $mode --address "127.0.0.1:${port}" --json)"
  grep -q '"pairingUrl": *"orca://pair?code=' <<<"$out" || { echo "FALLO: orca-ide pair ${mode} no da enlace" >&2; echo "$out" >&2; exit 1; }
  echo "    orca-ide pair ${mode:-(escritorio)}: OK"
done

if [ "$check_agents" = true ]; then
  echo "==> comprobando agentes"
  for bin in claude codex gh; do
    printf '    %s: ' "$bin"
    docker exec "$container" "$bin" --version 2>&1 | head -1
  done
fi

# Las terminales de Orca son shells de login: /etc/profile reinicia el PATH.
echo "==> comprobando el PATH en shells de login (como las terminales de Orca)"
login_bins="orca-ide"
[ "$check_agents" = true ] && login_bins="orca-ide claude codex gh"
for shell in bash sh; do
  for bin in $login_bins; do
    found="$(docker exec "$container" "$shell" -lc "command -v ${bin}" 2>/dev/null || true)"
    [ -n "$found" ] || { echo "FALLO: '${shell} -lc' no encuentra ${bin}" >&2; exit 1; }
    echo "    ${shell} -l: ${bin} -> ${found}"
  done
done

echo "OK: prueba de humo superada"
