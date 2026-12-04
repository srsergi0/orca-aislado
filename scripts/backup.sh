#!/usr/bin/env bash
#
# Copia de seguridad del volumen de una instancia (todo /home/orca: estado,
# claves de emparejamiento, worktrees, repos y credenciales de los agentes).
#
#   scripts/backup.sh [NOMBRE] [DIRECTORIO]   (o: make backup NAME=...)
#
# NOMBRE por defecto "main"; DIRECTORIO por defecto ./backups. Genera
# DIRECTORIO/orca-NOMBRE-home-AAAAMMDD-HHMMSS.tar.gz con un contenedor alpine
# efímero, sin red y con el volumen montado en solo lectura.
#
# Para que la copia sea consistente se PARA el contenedor durante el tar y se
# vuelve a arrancar al terminar. Con ORCA_BACKUP_LIVE=1 no se para (más rápido,
# pero puede capturar ficheros a medio escribir).
#
# OJO: el tar contiene secretos (tokens de agentes, claves de emparejamiento).
# Guárdalo cifrado o en un sitio de confianza.

set -euo pipefail

name="${1:-main}"
outdir="${2:-backups}"
alpine="${ORCA_ALPINE_IMAGE:-alpine:3.20}"
volume="orca-${name}-home"
container="orca-${name}"

docker volume inspect "$volume" >/dev/null 2>&1 || { echo "No existe el volumen ${volume}" >&2; exit 1; }
mkdir -p "$outdir"
outdir="$(cd "$outdir" && pwd)"
file="${volume}-$(date +%Y%m%d-%H%M%S).tar.gz"

was_running=false
if [ "$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null || echo false)" = true ]; then
  was_running=true
fi
restart() { [ "$was_running" = true ] && [ "${ORCA_BACKUP_LIVE:-0}" != 1 ] && docker start "$container" >/dev/null && echo "Arrancado de nuevo ${container}"; }

if [ "$was_running" = true ] && [ "${ORCA_BACKUP_LIVE:-0}" != 1 ]; then
  echo "Parando ${container} para una copia consistente..."
  docker stop "$container" >/dev/null
  trap restart EXIT
fi

docker run --rm --network none \
  -v "${volume}:/data:ro" \
  -v "${outdir}:/backup" \
  "$alpine" \
  sh -c "tar -C /data --numeric-owner -czf '/backup/${file}' . && chown $(id -u):$(id -g) '/backup/${file}' && chmod 600 '/backup/${file}'"

echo "Copia creada: ${outdir}/${file} ($(du -h "${outdir}/${file}" | cut -f1))"
