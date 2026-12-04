#!/usr/bin/env bash
#
# Restaura un tar creado por scripts/backup.sh en el volumen de una instancia.
#
#   scripts/restore.sh NOMBRE FICHERO.tar.gz [--yes]
#                                  (o: make restore NAME=... FILE=...)
#
# BORRA el contenido actual del volumen orca-NOMBRE-home y lo sustituye por el
# del tar (conservando dueños y permisos). Si el volumen no existe, lo crea. Si
# el contenedor estaba en marcha, lo para y lo vuelve a arrancar.
#
# El volumen creado aquí no lleva las etiquetas de Compose; al hacer `up`,
# Compose avisa de que "ya existe" y lo usa igualmente. El aviso es inofensivo.

set -euo pipefail

name="${1:-}"; file="${2:-}"; yes="${3:-}"
alpine="${ORCA_ALPINE_IMAGE:-alpine:3.20}"
if [ -z "$name" ] || [ ! -f "$file" ]; then echo "uso: $0 NOMBRE FICHERO.tar.gz [--yes]" >&2; exit 2; fi

volume="orca-${name}-home"
container="orca-${name}"
dir="$(cd "$(dirname "$file")" && pwd)"
base="$(basename "$file")"

if [ "$yes" != "--yes" ]; then
  read -r -p "Se va a SUSTITUIR todo el contenido de ${volume} por ${base}. ¿Seguir? [s/N] " answer
  case "$answer" in s|S|si|sí|y|Y|yes) ;; *) echo "Cancelado."; exit 1 ;; esac
fi

# Validar el tar antes de tocar nada.
docker run --rm --network none -v "${dir}:/backup:ro" "$alpine" tar -tzf "/backup/${base}" >/dev/null

was_running=false
if [ "$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null || echo false)" = true ]; then
  was_running=true
  echo "Parando ${container}..."
  docker stop "$container" >/dev/null
fi

docker volume inspect "$volume" >/dev/null 2>&1 || docker volume create "$volume" >/dev/null

docker run --rm --network none \
  -v "${volume}:/data" \
  -v "${dir}:/backup:ro" \
  "$alpine" \
  sh -c "find /data -mindepth 1 -delete && tar -C /data --numeric-owner -xzpf '/backup/${base}'"

echo "Restaurado ${base} en ${volume}"
if [ "$was_running" = true ]; then
  docker start "$container" >/dev/null
  echo "Arrancado de nuevo ${container}"
fi
