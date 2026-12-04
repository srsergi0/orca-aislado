# orca-aislado — atajos. `make help` para la lista.

NAME ?= main
PORT ?=
FILE ?=
IMAGE ?= orca-aislado:local
# `:=` y no `?=`: una ORCA_VERSION del entorno no debe colarse (Orca la exporta).
ORCA_VERSION := $(shell sed -n 's/^ARG ORCA_VERSION=//p' Dockerfile | head -1)

.PHONY: help new pair backup restore build build-agents smoke smoke-agents checksums

help: ## Muestra esta ayuda
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-14s %s\n", $$1, $$2}'

new: ## Crea una instancia: make new NAME=trabajo PORT=6770
	@test -n "$(PORT)" || { echo "Falta PORT: make new NAME=... PORT=..."; exit 2; }
	@scripts/new-instance.sh "$(NAME)" "$(PORT)"

pair: ## Muestra la URL de emparejamiento: make pair NAME=trabajo
	@scripts/pair.sh "$(NAME)"

backup: ## Copia del volumen a ./backups: make backup NAME=trabajo
	@scripts/backup.sh "$(NAME)"

restore: ## Restaura un backup: make restore NAME=trabajo FILE=backups/x.tar.gz
	@test -n "$(FILE)" || { echo "Falta FILE: make restore NAME=... FILE=..."; exit 2; }
	@scripts/restore.sh "$(NAME)" "$(FILE)"

build: ## Construye la imagen local sin agentes
	docker build --build-arg ORCA_VERSION=$(ORCA_VERSION) -t $(IMAGE) .

build-agents: ## Construye la imagen local con claude, codex y gh
	docker build --build-arg ORCA_VERSION=$(ORCA_VERSION) \
	  --build-arg INSTALL_CLAUDE=true --build-arg INSTALL_CODEX=true --build-arg INSTALL_GH=true \
	  -t $(IMAGE)-agents .

smoke: ## Prueba de humo de la imagen local
	scripts/smoke-test.sh $(IMAGE)

smoke-agents: ## Prueba de humo de la imagen local con agentes
	scripts/smoke-test.sh $(IMAGE)-agents --agents

checksums: ## Genera checksums/<versión>.sha256: make checksums ORCA_VERSION=v1.4.290
	scripts/update-checksums.sh $(ORCA_VERSION)
