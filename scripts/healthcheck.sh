#!/bin/bash
#
# Healthcheck del contenedor (adaptado de Orca-Headless, MIT).
#
# Un connect TCP solo demuestra que algo escucha. Primero se comprueba el
# contrato de disponibilidad de Orca en su salida:
#   --json  -> {"type":"orca_server_ready","schemaVersion":1,...}
#   texto   -> "Orca server ready"
# y luego que el puerto acepta conexiones. Exit 0 = sano, 1 = no sano.

set -eu

log_file="${ORCA_LOG_FILE:-/tmp/orca-serve.log}"
port="${ORCA_PORT:-6768}"

if [ ! -s "$log_file" ]; then
  echo "orca-healthcheck: todavía no hay salida en ${log_file}"
  exit 1
fi

if ! grep -qE '"type"[[:space:]]*:[[:space:]]*"orca_server_ready"' "$log_file" 2>/dev/null &&
   ! grep -q 'Orca server ready' "$log_file" 2>/dev/null; then
  echo "orca-healthcheck: Orca aún no ha informado de que está listo"
  exit 1
fi

if ! (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
  echo "orca-healthcheck: nada escucha en 127.0.0.1:${port}"
  exit 1
fi

echo "orca-healthcheck: listo en el puerto ${port}"
