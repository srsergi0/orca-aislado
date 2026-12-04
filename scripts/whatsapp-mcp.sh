#!/bin/sh
#
# whatsapp-mcp — lanza el servidor MCP de WhatsApp (stdio) que trae la imagen
# (variante -agents). Es el comando que se registra en Claude Code y Codex.
#
# El código y los binarios están en /opt/whatsapp-mcp (solo lectura). Todo lo
# que escribe en ejecución (sesión de WhatsApp, base de datos, token, puerto,
# bridge.log) va a /home/orca/.local/share/whatsapp-mcp, en el volumen: la
# imagen enlaza whatsapp-bridge/store y whatsapp-bridge/bridge.log ahí.
#
# Las variables se fijan aquí y no en la config de cada agente porque Codex no
# pasa el entorno completo a los servidores MCP.

set -eu

WHATSAPP_MCP_HOME=/opt/whatsapp-mcp
WHATSAPP_MCP_DATA=/home/orca/.local/share/whatsapp-mcp

export WHATSAPP_STORE_DIR="${WHATSAPP_MCP_DATA}/store"
# El auto-updater reescribe el código y los binarios en su sitio, y /opt es de
# solo lectura: se actualiza cambiando la imagen.
export WHATSAPP_AUTO_UPDATE=0

# Las claves de la sesión de WhatsApp no deben ser legibles por nadie más.
umask 077
mkdir -p "$WHATSAPP_STORE_DIR"

exec /opt/bun/bin/bun "${WHATSAPP_MCP_HOME}/whatsapp-mcp-bun/index.ts" "$@"
