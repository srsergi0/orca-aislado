# syntax=docker/dockerfile:1
#
# orca-aislado — servidor headless de Orca (orcad, stablyai/orca) aislado en un
# contenedor.
#
# Usa el paquete "solo servidor" que publica cada release de Orca para Linux
# (orca-server-linux-{x64,arm64}.tar.gz): orcad, el runtime de Node con el que
# corre y el CLI orca-ide. Sin Electron, GTK, X11 ni Xvfb. Ver
# docs/site/content/docs/remote-servers.mdx ("Install only the server on Linux").
#
# Basado en Orca-Headless (https://github.com/ivan-cavero/Orca-Headless,
# commit 885c4f6dddad, MIT). Ver NOTICE.

ARG DEBIAN_VERSION=bookworm


# ---------------------------------------------------------------------------
# Etapa 1 — descargar, verificar y desempaquetar el servidor
# ---------------------------------------------------------------------------
# En la plataforma de BUILD: solo se descarga y se desempaqueta, nada se ejecuta,
# así que un build multi-arquitectura no emula nada aquí.
FROM --platform=${BUILDPLATFORM} debian:${DEBIAN_VERSION}-slim AS fetch

# Versión de Orca por defecto. El CI la sobrescribe con la release a publicar.
ARG ORCA_VERSION=v1.4.326
ARG TARGETARCH

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/orca

RUN set -eux; \
    case "${ORCA_VERSION}" in v[0-9]*.[0-9]*.[0-9]*) ;; \
      *) echo "FATAL: ORCA_VERSION debe ser una versión concreta (vX.Y.Z), no '${ORCA_VERSION}'" >&2; exit 1 ;; \
    esac; \
    case "${TARGETARCH:-amd64}" in \
      amd64) arch=x64 ;; \
      arm64) arch=arm64 ;; \
      *) echo "FATAL: TARGETARCH no soportada: '${TARGETARCH:-}'" >&2; exit 1 ;; \
    esac; \
    tarball="orca-server-linux-${arch}.tar.gz"; \
    base="https://github.com/stablyai/orca/releases/download/${ORCA_VERSION}"; \
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -O "${base}/${tarball}"; \
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -O "${base}/orca-server-sha256sums.txt"; \
    # Verificación con el fichero de checksums que publica stablyai en la release.
    # Se exige que haya una línea para este tarball (no vale --ignore-missing a secas).
    grep -q "  ${tarball}\$" orca-server-sha256sums.txt \
      || { echo "FATAL: orca-server-sha256sums.txt no tiene entrada para ${tarball}" >&2; exit 1; }; \
    grep "  ${tarball}\$" orca-server-sha256sums.txt | sha256sum --check --strict -; \
    mkdir -p /opt/orca-server; \
    tar -xzf "${tarball}" -C /opt/orca-server --strip-components=1 --no-same-owner; \
    test -x /opt/orca-server/bin/orca-ide; \
    printf '%s\n' "${ORCA_VERSION}" > /opt/orca-server/IMAGE_VERSION; \
    chmod -R a+rX,go-w /opt/orca-server; \
    rm -rf /tmp/orca


# ---------------------------------------------------------------------------
# Etapa 2 — imagen final
# ---------------------------------------------------------------------------
FROM debian:${DEBIAN_VERSION}-slim AS runtime

ARG ORCA_VERSION=v1.4.326
ARG ORCA_USER=orca
ARG PUID=1000
ARG PGID=1000

# Agentes opcionales (por defecto desactivados). El Node que trae el servidor
# (v24) no incluye npm, así que si se pide Claude o Codex se instala Node.js 22
# desde nodejs.org (verificado con SHASUMS256.txt).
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
    HOME=/home/${ORCA_USER} \
    # Lo que el usuario actualice en su home (volumen) gana a lo de la imagen.
    PATH=/home/${ORCA_USER}/.local/bin:/opt/orca-server/bin:/opt/agents/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    # `npm install -g` (y el auto-updater de Claude Code) escriben en el volumen,
    # así funcionan aunque la raíz del contenedor sea de solo lectura.
    NPM_CONFIG_PREFIX=/home/${ORCA_USER}/.local \
    # Siempre el servidor Node (orcad); nunca intentar caer en Electron.
    ORCA_SERVE_RUNTIME=orcad \
    ORCA_SERVER_DIR=/opt/orca-server \
    ORCA_LOG_FILE=/tmp/orca-serve.log \
    ORCA_PORT=6768 \
    ORCA_PAIRING_ADDRESS=127.0.0.1 \
    ORCA_JSON=true

LABEL org.opencontainers.image.title="orca-aislado" \
      org.opencontainers.image.description="Servidor headless de Orca (orcad) aislado en Docker" \
      org.opencontainers.image.source="https://github.com/srsergi0/orca-aislado" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${ORCA_VERSION}"

# Lo mínimo para orcad y para que los agentes trabajen con repos: git, ssh
# (remotos git@), procps (ps/kill desde terminales) y tini como init.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates curl git openssh-client procps tini; \
    rm -rf /var/lib/apt/lists/*

# Usuario sin privilegios.
RUN set -eux; \
    for id_name in "$(getent passwd "${PUID}" | cut -d: -f1)" "$(getent group "${PGID}" | cut -d: -f1)"; do \
      [ -z "${id_name}" ] || [ "${id_name}" = "${ORCA_USER}" ] && continue; \
      userdel -r "${id_name}" 2>/dev/null || groupdel "${id_name}" 2>/dev/null || true; \
    done; \
    groupadd --gid "${PGID}" "${ORCA_USER}"; \
    useradd --uid "${PUID}" --gid "${PGID}" --create-home --shell /bin/bash --no-log-init "${ORCA_USER}"; \
    # Se crean en la imagen para que el volumen se inicialice con ellos y con el
    # dueño correcto (si no, el runtime los crearía como root).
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

# Las terminales que abre Orca son shells de login: /etc/profile de Debian
# reinicia el PATH y se perderían /opt/agents/bin, /opt/orca-server/bin y
# ~/.local/bin. Se vuelven a poner con el mismo orden que el ENV de la imagen
# (cada uno se antepone al anterior).
COPY <<'EOF' /etc/profile.d/orca-path.sh
# orca-aislado: PATH de la imagen también en shells de login.
for orca_path_dir in /opt/agents/bin /opt/orca-server/bin "${HOME:-/home/orca}/.local/bin"; do
  case ":${PATH}:" in
    *":${orca_path_dir}:"*) ;;
    *) PATH="${orca_path_dir}:${PATH}" ;;
  esac
done
unset orca_path_dir
export PATH
EOF

COPY --from=fetch /opt/orca-server /opt/orca-server
COPY LICENSE NOTICE /usr/share/licenses/orca-aislado/

COPY entrypoint.sh /usr/local/bin/orca-entrypoint
COPY scripts/healthcheck.sh /usr/local/bin/orca-healthcheck
COPY scripts/pairing-url.sh /usr/local/bin/orca-pairing-url

RUN chmod 0755 /usr/local/bin/orca-entrypoint /usr/local/bin/orca-healthcheck \
      /usr/local/bin/orca-pairing-url \
 # Licencia de Orca (la trae el tarball) en la ruta estándar.
 && install -D -m 0644 /opt/orca-server/LICENSE /usr/share/licenses/orca/LICENSE \
 && HOME=/tmp /opt/orca-server/bin/orca-ide --version

USER ${ORCA_USER}
WORKDIR /home/${ORCA_USER}

EXPOSE 6768

# Disponibilidad según el contrato de Orca en stdout
# ({"type":"orca_server_ready",...}) y luego un connect TCP.
HEALTHCHECK --interval=15s --timeout=10s --start-period=60s --retries=3 \
  CMD ["/usr/local/bin/orca-healthcheck"]

# tini como PID 1: recoge zombis de terminales/agentes y reenvía señales.
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/orca-entrypoint"]
