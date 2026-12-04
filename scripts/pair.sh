#!/usr/bin/env bash
#
# Genera un enlace de emparejamiento para una instancia sin leer logs ni
# reiniciar nada (usa `orca-ide pair` contra el orcad que ya corre).
#
#   scripts/pair.sh [NOMBRE] [--mobile] [--address HOST[:PUERTO]] [--raw]
#   make pair NAME=trabajo                 # enlace para otro Orca (PC)
#   make pair NAME=trabajo MOBILE=1        # QR + enlace para Orca Mobile
#
# NOMBRE es el de la instancia (contenedor orca-NOMBRE); por defecto "main".
# La dirección por defecto es ORCA_PAIRING_ADDRESS:ORCA_HOST_PORT del contenedor,
# es decir, la que marca el cliente (p. ej. la IP de Tailscale del host).
# --raw imprime solo la URL orca://pair?code=... (para scripts).
#
# Un enlace sin usar se reutiliza; el que ya usó un cliente deja de servir y
# `orca-ide pair` crea otro. Los clientes ya emparejados no se ven afectados.

set -euo pipefail

name="main"; mobile=""; address=""; raw=false
while [ $# -gt 0 ]; do
  case "$1" in
    --mobile) mobile="--mobile" ;;
    --address) address="${2:?falta valor para --address}"; shift ;;
    --raw) raw=true ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) name="$1" ;;
  esac
  shift
done
container="orca-${name}"

docker inspect "$container" >/dev/null 2>&1 || {
  echo "No existe el contenedor ${container}. ¿Está arrancada la instancia '${name}'?" >&2; exit 1; }

deadline=$((SECONDS + 120))
until [ "$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container")" = healthy ]; do
  [ "$(docker inspect -f '{{.State.Running}}' "$container")" = true ] || {
    echo "${container} no está en marcha." >&2; exit 1; }
  [ "$SECONDS" -lt "$deadline" ] || { echo "${container} no llega a healthy; mira 'docker logs ${container}'." >&2; exit 1; }
  sleep 2
done

if [ -z "$address" ]; then
  env_of() { docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$container" | sed -n "s/^$1=//p" | tail -1; }
  address="$(env_of ORCA_PAIRING_ADDRESS)"
  host_port="$(env_of ORCA_HOST_PORT)"
  # Mismo criterio que el entrypoint: a un host/IP sin puerto se le añade el
  # puerto publicado en el host (si no, el enlace apuntaría al 6768 interno).
  case "$address" in
    *://*|\[*\]:*|*:*:*|*:*) ;;
    *) address="${address}:${host_port:-6768}" ;;
  esac
fi
case "$address" in
  127.0.0.1*|localhost*|\[::1\]*)
    echo "AVISO: la dirección es ${address}: el enlace solo sirve desde este host." >&2
    echo "       Pon ORCA_PAIRING_ADDRESS (IP de Tailscale) o usa --address/ADDRESS=." >&2 ;;
esac

if [ "$raw" = true ]; then
  docker exec "$container" orca-ide pair $mobile --address "$address" --json \
    | grep -o '"pairingUrl": *"orca://pair?code=[^"]*"' | head -1 | grep -o 'orca://[^"]*'
  exit 0
fi

docker exec "$container" orca-ide pair $mobile --address "$address"
echo
if [ -n "$mobile" ]; then
  echo "En el teléfono (en la MISMA tailnet que este host): Orca Mobile -> Pair, escanea el QR o pega el enlace."
else
  echo "En el PC cliente:  orca environment add --name ${name} --pairing-code '<enlace de arriba>'"
  echo "o en la app: Settings -> Remote Orca Servers -> Add Server."
fi
