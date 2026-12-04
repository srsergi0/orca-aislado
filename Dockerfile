# syntax=docker/dockerfile:1
#
# orca-aislado — `orca serve` (stablyai/orca) aislado en un contenedor sin
# escritorio.
#
# Basado en Orca-Headless (https://github.com/ivan-cavero/Orca-Headless,
# commit 885c4f6dddad, MIT). Ver NOTICE.
#
# Referencia aguas arriba:
#   https://github.com/stablyai/orca/blob/main/docs/reference/headless-linux-server.md
#
# Decisiones de diseño:
#   * Ubuntu 24.04: está en la matriz soportada por Orca y su guía headless
#     publica la lista exacta de paquetes (nombres con sufijo t64).
#   * El AppImage se descarga, se VERIFICA (sha256 + sha512) y se extrae con
#     unsquashfs en una etapa aparte: no hace falta FUSE y los ~270 MB del
#     AppImage nunca acaban en una capa de la imagen final.
#   * El contenedor corre como usuario sin privilegios (uid/gid 1000).
#   * Los agentes (Claude Code, Codex, gh) son opcionales y van en /opt/agents,
#     propiedad del usuario orca.

ARG UBUNTU_VERSION=24.04


# ---------------------------------------------------------------------------
# Etapa 1 — descargar, verificar y extraer el AppImage de Orca
# ---------------------------------------------------------------------------
# Se fija a la plataforma de BUILD: la extracción solo LEE el squashfs, nunca
# ejecuta el AppImage, así que un build multi-arquitectura no emula nada aquí.
FROM --platform=${BUILDPLATFORM} ubuntu:${UBUNTU_VERSION} AS fetch

# Versión de Orca por defecto. El CI la sobrescribe con la release a publicar.
# Debe existir checksums/<versión>.sha256 (lo rellena el workflow de
# actualización o scripts/update-checksums.sh).
ARG ORCA_VERSION=v1.4.290
ARG TARGETARCH

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl file openssl squashfs-tools \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/orca

COPY checksums/ /checksums/

RUN set -eux; \
    case "${ORCA_VERSION}" in v[0-9]*.[0-9]*.[0-9]*) ;; \
      *) echo "FATAL: ORCA_VERSION debe ser una versión concreta (vX.Y.Z), no '${ORCA_VERSION}'" >&2; exit 1 ;; \
    esac; \
    case "${TARGETARCH:-amd64}" in \
      amd64) asset="orca-linux.AppImage";       manifest="latest-linux.yml" ;; \
      arm64) asset="orca-linux-arm64.AppImage"; manifest="latest-linux-arm64.yml" ;; \
      *) echo "FATAL: TARGETARCH no soportada: '${TARGETARCH:-}'" >&2; exit 1 ;; \
    esac; \
    base="https://github.com/stablyai/orca/releases/download/${ORCA_VERSION}"; \
    curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o orca.AppImage "${base}/${asset}"; \
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -o manifest.yml "${base}/${manifest}"; \
    \
    # 1) sha256 contra el fichero de checksums del repo (por versión).
    sums="/checksums/${ORCA_VERSION}.sha256"; \
    [ -s "${sums}" ] || { echo "FATAL: falta ${sums#/}; ejecuta scripts/update-checksums.sh ${ORCA_VERSION}" >&2; exit 1; }; \
    expected256="$(awk -v a="${asset}" '$2 == a { print $1 }' "${sums}")"; \
    [ -n "${expected256}" ] || { echo "FATAL: ${sums#/} no tiene entrada para ${asset}" >&2; exit 1; }; \
    actual256="$(sha256sum orca.AppImage | cut -d' ' -f1)"; \
    [ "${actual256}" = "${expected256}" ] || { echo "FATAL: sha256 de ${asset} no coincide: ${actual256} != ${expected256}" >&2; exit 1; }; \
    \
    # 2) sha512 contra el manifiesto que publica stablyai en la propia release
    #    (latest-linux*.yml de electron-builder; base64 del digest binario).
    grep -qx "path: ${asset}" manifest.yml || { echo "FATAL: ${manifest} no describe ${asset}" >&2; exit 1; }; \
    expected512="$(sed -n 's/^sha512: *//p' manifest.yml)"; \
    actual512="$(openssl dgst -sha512 -binary orca.AppImage | base64 -w0)"; \
    [ -n "${expected512}" ] && [ "${actual512}" = "${expected512}" ] || { echo "FATAL: sha512 de ${asset} no coincide con ${manifest}" >&2; exit 1; }; \
    echo "AppImage verificado: sha256=${actual256}"; \
    \
    LC_ALL=C file orca.AppImage | grep -q 'ELF .* executable'; \
    # Extraer sin ejecutar: un AppImage es un runtime ELF seguido de un squashfs.
    # La firma 'hsqs' puede aparecer por casualidad en el runtime, así que cada
    # offset candidato se valida extrayendo desde él.
    squashfs_offset=""; \
    for candidate in $(grep -abo 'hsqs' orca.AppImage | cut -d: -f1); do \
      if unsquashfs -q -o "${candidate}" -d /opt/orca/app orca.AppImage >/dev/null 2>&1; then \
        squashfs_offset="${candidate}"; break; \
      fi; \
      rm -rf /opt/orca/app; \
    done; \
    [ -n "${squashfs_offset}" ] || { echo "FATAL: no se encontró el squashfs en el AppImage" >&2; exit 1; }; \
    test -x /opt/orca/app/AppRun; \
    rm -f orca.AppImage manifest.yml; \
    printf '%s\n' "${ORCA_VERSION}" > /opt/orca/VERSION; \
    chmod -R a+rX /opt/orca/app

# La licencia de Orca no viaja dentro del AppImage; se descarga la de la versión
# empaquetada (capa propia para no invalidar la descarga grande).
RUN set -eux; \
    curl -fL --retry 3 --retry-all-errors \
      "https://raw.githubusercontent.com/stablyai/orca/${ORCA_VERSION}/LICENSE" \
      -o /opt/orca/LICENSE.orca; \
    grep -q 'MIT License' /opt/orca/LICENSE.orca


# ---------------------------------------------------------------------------
# Etapa 2 — imagen final
# ---------------------------------------------------------------------------
FROM ubuntu:${UBUNTU_VERSION} AS runtime

ARG ORCA_VERSION=v1.4.290
ARG ORCA_USER=orca
ARG PUID=1000
ARG PGID=1000

# Agentes opcionales (por defecto desactivados). Si se pide Claude o Codex se
# instala Node.js 22 desde nodejs.org (verificado con SHASUMS256.txt).
ARG INSTALL_CLAUDE=false
ARG INSTALL_CODEX=false
ARG INSTALL_GH=false
ARG NODE_VERSION=22.23.5
ARG GH_VERSION=2.106.1
ARG CLAUDE_CODE_VERSION=latest
ARG CODEX_VERSION=latest

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    # Sin GPU: GL por software o Electron aborta.
    LIBGL_ALWAYS_SOFTWARE=1 \
    HOME=/home/${ORCA_USER} \
    # Orden: lo que el usuario actualice en su home (volumen) gana a lo que trae
    # la imagen en /opt/agents.
    PATH=/home/${ORCA_USER}/.local/bin:/opt/orca/bin:/opt/agents/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    # `npm install -g` (y el auto-updater de Claude Code) escriben en el volumen,
    # así funcionan aunque la raíz del contenedor sea de solo lectura.
    NPM_CONFIG_PREFIX=/home/${ORCA_USER}/.local \
    ORCA_APP_DIR=/opt/orca/app \
    ORCA_LOG_FILE=/tmp/orca-serve.log \
    ORCA_PORT=6768 \
    ORCA_PAIRING_ADDRESS=127.0.0.1 \
    ORCA_JSON=true \
    ORCA_NO_SANDBOX=true

LABEL org.opencontainers.image.title="orca-aislado" \
      org.opencontainers.image.description="Orca headless (orca serve) aislado en Docker" \
      org.opencontainers.image.source="https://github.com/srsergi0/orca-aislado" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${ORCA_VERSION}"

# Paquetes de la guía headless oficial de Orca (Ubuntu 24.04) + netcat para el
# healthcheck.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates curl file git jq netcat-openbsd xvfb zlib1g-dev \
      libgtk-3-0t64 libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libgbm1 \
      libasound2t64 libxtst6 libcups2t64 libdrm2 libxkbcommon0 libpango-1.0-0 \
      libcairo2 libatspi2.0-0t64 libxcomposite1 libxdamage1 libxfixes3 \
      libxrandr2 libxrender1 libx11-xcb1 libxcb-dri3-0 libxss1; \
    rm -rf /var/lib/apt/lists/*

# Usuario sin privilegios. ubuntu:24.04 ya usa 1000 para la cuenta `ubuntu`
# (que además está en sudo), así que se reclama ese id.
RUN set -eux; \
    for id_name in "$(getent passwd "${PUID}" | cut -d: -f1)" "$(getent group "${PGID}" | cut -d: -f1)"; do \
      [ -z "${id_name}" ] || [ "${id_name}" = "${ORCA_USER}" ] && continue; \
      userdel -r "${id_name}" 2>/dev/null || groupdel "${id_name}" 2>/dev/null || true; \
    done; \
    groupadd --gid "${PGID}" "${ORCA_USER}"; \
    useradd --uid "${PUID}" --gid "${PGID}" --create-home --shell /bin/bash --no-log-init "${ORCA_USER}"; \
    # Estos directorios se crean en la imagen para que el volumen se inicialice
    # con ellos y con el dueño correcto (si no, el runtime los crearía como root).
    install -d -o "${ORCA_USER}" -g "${PGID}" -m 0755 \
      "/home/${ORCA_USER}/.config" "/home/${ORCA_USER}/.local" \
      "/home/${ORCA_USER}/.local/bin" "/home/${ORCA_USER}/.local/share" \
      "/home/${ORCA_USER}/.local/state" "/home/${ORCA_USER}/.cache" \
      "/home/${ORCA_USER}/orca" "/home/${ORCA_USER}/orca/workspaces" \
      "/home/${ORCA_USER}/projects"; \
    install -d -o "${ORCA_USER}" -g "${PGID}" -m 0755 /opt/agents /opt/agents/bin

# Agentes opcionales. Van en /opt/agents (propiedad de orca): con read_only:
# false se pueden actualizar ahí mismo; con la raíz en solo lectura, `npm i -g`
# instala la versión nueva en ~/.local (volumen), que va antes en el PATH.
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    if [ "${INSTALL_CLAUDE}" = "true" ] || [ "${INSTALL_CODEX}" = "true" ]; then \
      case "${arch}" in amd64) node_arch=x64 ;; arm64) node_arch=arm64 ;; *) exit 1 ;; esac; \
      node_tgz="node-v${NODE_VERSION}-linux-${node_arch}.tar.gz"; \
      cd /tmp; \
      curl -fsSLO --retry 3 --retry-all-errors "https://nodejs.org/dist/v${NODE_VERSION}/${node_tgz}"; \
      curl -fsSLO --retry 3 --retry-all-errors "https://nodejs.org/dist/v${NODE_VERSION}/SHASUMS256.txt"; \
      grep " ${node_tgz}\$" SHASUMS256.txt | sha256sum -c -; \
      tar -xzf "${node_tgz}" -C /usr/local --strip-components=1 --no-same-owner \
        --exclude='*/CHANGELOG.md' --exclude='*/README.md'; \
      rm -f "${node_tgz}" SHASUMS256.txt; \
      node --version; \
    fi; \
    pkgs=""; \
    [ "${INSTALL_CLAUDE}" = "true" ] && pkgs="${pkgs} @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}"; \
    [ "${INSTALL_CODEX}" = "true" ] && pkgs="${pkgs} @openai/codex@${CODEX_VERSION}"; \
    if [ -n "${pkgs}" ]; then \
      npm install -g --prefix /opt/agents --cache /tmp/npm-cache --no-fund --no-audit ${pkgs}; \
      rm -rf /tmp/npm-cache; \
    fi; \
    if [ "${INSTALL_GH}" = "true" ]; then \
      gh_tgz="gh_${GH_VERSION}_linux_${arch}.tar.gz"; \
      cd /tmp; \
      curl -fsSLO --retry 3 --retry-all-errors "https://github.com/cli/cli/releases/download/v${GH_VERSION}/${gh_tgz}"; \
      curl -fsSLO --retry 3 --retry-all-errors "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_checksums.txt"; \
      grep " ${gh_tgz}\$" "gh_${GH_VERSION}_checksums.txt" | sha256sum -c -; \
      tar -xzf "${gh_tgz}" --strip-components=2 -C /opt/agents/bin "gh_${GH_VERSION}_linux_${arch}/bin/gh"; \
      rm -f "${gh_tgz}" "gh_${GH_VERSION}_checksums.txt"; \
    fi; \
    chown -R "${PUID}:${PGID}" /opt/agents; \
    # Nada en el home debe quedar de root: se copia al volumen en el primer uso.
    test -z "$(find "/home/${ORCA_USER}" ! -user "${PUID}" -print -quit)"; \
    ls -la /opt/agents/bin

COPY --from=fetch /opt/orca/app /opt/orca/app
COPY --from=fetch /opt/orca/VERSION /opt/orca/VERSION
COPY --from=fetch /opt/orca/LICENSE.orca /usr/share/licenses/orca/LICENSE
COPY LICENSE NOTICE /usr/share/licenses/orca-aislado/

COPY entrypoint.sh /usr/local/bin/orca-entrypoint
COPY scripts/healthcheck.sh /usr/local/bin/orca-healthcheck
COPY scripts/pairing-url.sh /usr/local/bin/orca-pairing-url

# /opt/orca/bin/orca-ide: punto de entrada estable del CLI. Se llama `orca-ide`
# y no `orca` porque aguas arriba reservan ese nombre (lector de pantalla GNOME).
RUN chmod 0755 /usr/local/bin/orca-entrypoint /usr/local/bin/orca-healthcheck \
      /usr/local/bin/orca-pairing-url \
 && mkdir -p /opt/orca/bin \
 && ln -sfn /opt/orca/app/resources/bin/orca-ide /opt/orca/bin/orca-ide \
 && /opt/orca/bin/orca-ide --version

USER ${ORCA_USER}
WORKDIR /home/${ORCA_USER}

EXPOSE 6768

# La disponibilidad se comprueba con el contrato de Orca en stdout
# ({"type":"orca_server_ready",...}) y luego con un connect TCP.
HEALTHCHECK --interval=15s --timeout=10s --start-period=90s --retries=3 \
  CMD ["/usr/local/bin/orca-healthcheck"]

ENTRYPOINT ["/usr/local/bin/orca-entrypoint"]
