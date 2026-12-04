#!/usr/bin/env bash
#
# Crea una instancia nueva e independiente de Orca:
#
#   scripts/new-instance.sh NOMBRE PUERTO        (o: make new NAME=... PORT=...)
#
# Genera instances/NOMBRE/compose.yaml y instances/NOMBRE/.env (más el
# complemento opcional de gVisor). Cada instancia
# tiene su propio contenedor (orca-NOMBRE), volumen (orca-NOMBRE-home) y red
# (orca-NOMBRE-net), así que no comparten estado ni credenciales.
#
# La carpeta instances/NOMBRE es un stack válido de Dockge: apunta Dockge a
# instances/ (o copia la carpeta a su directorio de stacks).

set -euo pipefail

name="${1:-}"; port="${2:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"

usage() { echo "uso: $0 NOMBRE PUERTO   (NOMBRE: [a-z0-9][a-z0-9_-]*, PUERTO: 1024-65535)" >&2; exit 2; }
[[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,40}$ ]] || usage
[ "$name" != main ] || { echo "FATAL: 'main' es la instancia del compose.yaml raíz; elige otro nombre" >&2; exit 1; }
if ! [[ "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1024 ] || [ "$port" -gt 65535 ]; then usage; fi

dir="${root}/instances/${name}"
[ ! -e "$dir" ] || { echo "FATAL: ${dir#"$root"/} ya existe" >&2; exit 1; }

# Avisar si otra instancia ya usa ese puerto.
if [ -n "$(grep -lsx "ORCA_HOST_PORT=${port}" "${root}"/instances/*/.env "${root}/.env" 2>/dev/null || true)" ]; then
  echo "FATAL: el puerto ${port} ya lo usa otra instancia:" >&2
  grep -lsx "ORCA_HOST_PORT=${port}" "${root}"/instances/*/.env "${root}/.env" >&2
  exit 1
fi

mkdir -p "$dir"
# El valor por defecto de ORCA_INSTANCE pasa a ser NOMBRE: aunque se pierda el
# .env, el compose sigue apuntando a su propio contenedor, volumen y red.
sed "s/\${ORCA_INSTANCE:-main}/\${ORCA_INSTANCE:-${name}}/g" "${root}/compose.yaml" >"${dir}/compose.yaml"
# Complemento opcional para gVisor (ORCA_RUNTIME=runsc); ver README.
cp "${root}/compose.gvisor.yaml" "${dir}/compose.gvisor.yaml"
mkdir -p "${dir}/gvisor"
cp "${root}/gvisor/resolv.conf" "${dir}/gvisor/resolv.conf"
sed -e "s/^ORCA_INSTANCE=.*/ORCA_INSTANCE=${name}/" \
    -e "s/^ORCA_HOST_PORT=.*/ORCA_HOST_PORT=${port}/" \
    "${root}/.env.example" >"${dir}/.env"
chmod 600 "${dir}/.env"

cat <<MSG
Instancia '${name}' creada en ${dir#"$root"/}/
  contenedor : orca-${name}
  volumen    : orca-${name}-home
  red        : orca-${name}-net
  puerto     : ${port}

Siguientes pasos:
  1. Edita ${dir#"$root"/}/.env (ORCA_BIND_IP, ORCA_PAIRING_ADDRESS, ORCA_TAG...).
  2. docker compose --project-directory ${dir#"$root"/} up -d
  3. make pair NAME=${name}
MSG
