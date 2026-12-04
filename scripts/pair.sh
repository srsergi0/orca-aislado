#!/usr/bin/env bash
#
# Saca el código/URL de emparejamiento de una instancia sin leer logs a mano.
#
#   scripts/pair.sh [NOMBRE] [--raw]       (o: make pair NAME=...)
#
# NOMBRE es el de la instancia (contenedor orca-NOMBRE); por defecto "main".
# Espera hasta 120 s a que el contenedor esté healthy. --raw imprime solo la URL.

set -euo pipefail

name="main"; raw=""
for arg in "$@"; do
  case "$arg" in
    --raw) raw="--raw" ;;
    *) name="$arg" ;;
  esac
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

exec docker exec "$container" orca-pairing-url $raw
