#!/usr/bin/env bash
#
# Genera checksums/<versión>.sha256 con el sha256 de los AppImage de Linux de una
# release de stablyai/orca.
#
#   scripts/update-checksums.sh v1.4.290
#
# Fuente del sha256: el campo `digest` que GitHub calcula para cada asset de la
# release. Si la API no lo da, se descarga el asset y se verifica antes contra el
# sha512 que publica stablyai en latest-linux*.yml (manifiesto de
# electron-builder); solo entonces se calcula el sha256.
#
# El Dockerfile vuelve a comprobar AMBOS (sha256 de este fichero y sha512 del
# manifiesto), así que un fichero manipulado aquí no basta para colar un binario.
#
# Usa `gh` si está disponible (con GH_TOKEN en CI); si no, curl sin autenticar.

set -euo pipefail

version="${1:-}"
case "$version" in
  v[0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "uso: $0 vX.Y.Z" >&2; exit 2 ;;
esac

repo="stablyai/orca"
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${root}/checksums/${version}.sha256"
base="https://github.com/${repo}/releases/download/${version}"

api() {
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    gh api "$1"
  else
    curl -fsSL -H 'Accept: application/vnd.github+json' "https://api.github.com/$1"
  fi
}

release_json="$(api "repos/${repo}/releases/tags/${version}")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

: >"${tmp}/sums"
for pair in "orca-linux.AppImage:latest-linux.yml" "orca-linux-arm64.AppImage:latest-linux-arm64.yml"; do
  asset="${pair%%:*}"; manifest="${pair#*:}"
  digest="$(printf '%s' "$release_json" | jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .digest // empty')"
  if printf '%s' "$release_json" | jq -e --arg n "$asset" '[.assets[] | select(.name == $n)] | length == 0' >/dev/null; then
    echo "FATAL: la release ${version} no tiene ${asset}" >&2; exit 1
  fi
  case "$digest" in
    sha256:*) sha="${digest#sha256:}"
              echo "${asset}: sha256 desde la API de GitHub" >&2 ;;
    *)
      echo "${asset}: la API no da digest; descargando y verificando contra ${manifest}" >&2
      curl -fL --retry 5 --retry-all-errors -o "${tmp}/${asset}" "${base}/${asset}"
      curl -fsSL --retry 5 --retry-all-errors -o "${tmp}/${manifest}" "${base}/${manifest}"
      grep -qx "path: ${asset}" "${tmp}/${manifest}"
      expected512="$(sed -n 's/^sha512: *//p' "${tmp}/${manifest}")"
      actual512="$(openssl dgst -sha512 -binary "${tmp}/${asset}" | base64 -w0)"
      if [ -z "$expected512" ] || [ "$actual512" != "$expected512" ]; then
        echo "FATAL: sha512 de ${asset} no coincide con ${manifest}" >&2; exit 1
      fi
      sha="$(sha256sum "${tmp}/${asset}" | cut -d' ' -f1)"
      rm -f "${tmp}/${asset}" ;;
  esac
  printf '%s' "$sha" | grep -qE '^[0-9a-f]{64}$' || { echo "FATAL: sha256 inválido para ${asset}" >&2; exit 1; }
  printf '%s  %s\n' "$sha" "$asset" >>"${tmp}/sums"
done

if [ -s "$out" ] && ! cmp -s "$out" "${tmp}/sums"; then
  echo "FATAL: ${out#"$root"/} ya existe con otro contenido. Una release no debería" >&2
  echo "       cambiar sus binarios; revísalo a mano antes de sobrescribirlo." >&2
  diff "$out" "${tmp}/sums" >&2 || true
  exit 1
fi

mkdir -p "$(dirname "$out")"
cp "${tmp}/sums" "$out"
echo "Escrito ${out#"$root"/}:" >&2
cat "$out"
