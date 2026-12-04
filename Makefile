# orca-aislado — atajos. `make help` para la lista.

NAME ?= main
PORT ?=
FILE ?=
MOBILE ?=
ADDRESS ?=
IMAGE ?= orca-aislado:local
# `:=` y no `?=`: una ORCA_VERSION del entorno no debe colarse (Orca la exporta).
ORCA_VERSION := $(shell sed -n 's/^ARG ORCA_VERSION=//p' Dockerfile | head -1)
# WhatsApp MCP (solo en build-agents): `latest` se resuelve aquí a un tag
# concreto para que la caché de Docker no reutilice una versión vieja.
WHATSAPP_MCP_VERSION ?= latest

.PHONY: help new pair backup restore build build-agents smoke smoke-agents

help: ## Muestra esta ayuda
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-14s %s\n", $$1, $$2}'

new: ## Crea una instancia: make new NAME=trabajo PORT=6770
	@test -n "$(PORT)" || { echo "Falta PORT: make new NAME=... PORT=..."; exit 2; }
	@scripts/new-instance.sh "$(NAME)" "$(PORT)"

pair: ## Enlace de emparejamiento: make pair NAME=trabajo [MOBILE=1] [ADDRESS=ip:puerto]
	@scripts/pair.sh "$(NAME)" $(if $(MOBILE),--mobile) $(if $(ADDRESS),--address "$(ADDRESS)")

backup: ## Copia del volumen a ./backups: make backup NAME=trabajo
	@scripts/backup.sh "$(NAME)"

restore: ## Restaura un backup: make restore NAME=trabajo FILE=backups/x.tar.gz
	@test -n "$(FILE)" || { echo "Falta FILE: make restore NAME=... FILE=..."; exit 2; }
	@scripts/restore.sh "$(NAME)" "$(FILE)"

build: ## Construye la imagen local sin agentes
	docker build --build-arg ORCA_VERSION=$(ORCA_VERSION) -t $(IMAGE) .

build-agents: ## Construye la imagen local con claude, codex, gh y WhatsApp MCP
	@wa="$(WHATSAPP_MCP_VERSION)"; \
	if [ "$$wa" = latest ]; then \
	  wa="$$(curl -fsSL https://api.github.com/repos/srsergi0/whatsapp-mcp/releases/latest \
	        | sed -n 's/^ *"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"; \
	  [ -n "$$wa" ] || wa=latest; \
	fi; \
	echo "WhatsApp MCP: $$wa"; \
	set -x; docker build --build-arg ORCA_VERSION=$(ORCA_VERSION) \
	  --build-arg INSTALL_CLAUDE=true --build-arg INSTALL_CODEX=true --build-arg INSTALL_GH=true \
	  --build-arg INSTALL_WHATSAPP_MCP=true --build-arg WHATSAPP_MCP_VERSION="$$wa" \
	  -t $(IMAGE)-agents .

smoke: ## Prueba de humo de la imagen local
	scripts/smoke-test.sh $(IMAGE)

smoke-agents: ## Prueba de humo de la imagen local con agentes
	scripts/smoke-test.sh $(IMAGE)-agents --agents
