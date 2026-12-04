#!/bin/sh
#
# Imprime la información de emparejamiento de un Orca headless en marcha
# (adaptado de Orca-Headless, MIT). Se instala en la imagen como
# /usr/local/bin/orca-pairing-url. Desde el host, usa `make pair NAME=...` o
# scripts/pair.sh.
#
# Orca genera el enlace al arrancar y lo escribe en su salida de disponibilidad;
# no hay comando para pedir uno nuevo a un runtime en marcha, así que se lee el
# log que duplica el entrypoint.
#
#   orca-pairing-url          salida legible
#   orca-pairing-url --raw    solo la URL orca://pair?code=... (para scripts)

set -eu

log_file="${ORCA_LOG_FILE:-/tmp/orca-serve.log}"
raw=false
[ "${1:-}" = "--raw" ] && raw=true

if [ ! -s "$log_file" ]; then
  echo "Aún no hay salida de Orca en ${log_file}. Espera unos segundos." >&2
  exit 1
fi

pairing=$(grep -o 'orca://pair?code=[A-Za-z0-9_-]*' "$log_file" 2>/dev/null | tail -1 || true)

if [ "$raw" = true ]; then
  [ -n "$pairing" ] || { echo "Orca no ha publicado todavía la URL de emparejamiento." >&2; exit 1; }
  printf '%s\n' "$pairing"
  exit 0
fi

web=$(grep -oE '"webClientUrl":"https?://[^"]+' "$log_file" 2>/dev/null |
  tail -1 | grep -oE 'https?://[^"]+' || true)
[ -n "$web" ] || web=$(grep -oE 'Web client URL: https?://[^ ]+' "$log_file" 2>/dev/null |
  tail -1 | sed 's/^Web client URL: //' || true)
advertised=$(grep -oE '"advertisedEndpoint":"[^"]*"' "$log_file" 2>/dev/null | tail -1 | cut -d'"' -f4 || true)
[ -n "$advertised" ] || advertised=$(grep -oE 'Advertised endpoint: [^ ]+' "$log_file" 2>/dev/null |
  tail -1 | sed 's/^Advertised endpoint: //' || true)
scope=$(printf '%s' "$pairing" | sed 's|.*code=||' | base64 -d 2>/dev/null |
  grep -oE '"scope":"[^"]*"' | cut -d'"' -f4 || true)

if [ -z "$pairing" ] && [ -z "$web" ]; then
  echo "Orca no ha publicado todavía un enlace de emparejamiento." >&2
  echo "Busca el motivo en el log: grep -o '\"pairing\":{[^}]*}' ${log_file}" >&2
  exit 1
fi

echo "Alcance       : ${scope:-desconocido}"
[ -n "$advertised" ] && echo "Anunciado     : ${advertised}"
echo
if [ -n "$pairing" ]; then
  echo "URL de emparejamiento:"
  echo
  echo "  ${pairing}"
  echo
  echo "Desde el cliente:  orca environment add --name <nombre> --pairing-code '${pairing}'"
  echo "o en la app: Settings -> Remote Orca Servers -> Add Server."
  echo
fi
if [ -n "$web" ]; then
  echo "Cliente web (lleva el código incrustado):"
  echo
  echo "  ${web}"
  echo
fi
if [ "${scope:-}" = "mobile" ]; then
  echo "Enlace de alcance MÓVIL: sirve para Orca Mobile, no para un cliente de"
  echo "escritorio. Quita --mobile-pairing de ORCA_EXTRA_ARGS y reinicia."
fi
