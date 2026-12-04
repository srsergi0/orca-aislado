# orca-aislado

Ejecuta [Orca](https://github.com/stablyai/orca) en modo headless (`orca serve`)
dentro de un contenedor Docker endurecido, para conectarte a él desde la app de
Orca o desde el CLI de otra máquina.

- Imagen propia: `ghcr.io/srsergi0/orca-aislado` (amd64 + arm64), con un tag por
  cada versión de Orca (`1.4.290`) y `latest`. Variante con agentes: `-agents`.
- Sigue las releases de Orca solo: un workflow diario construye, verifica y
  publica cada versión nueva.
- El AppImage de Orca se verifica (sha256 y sha512) antes de extraerlo.
- Un único `compose.yaml` apto para Dockge, con usuario no root, raíz de solo
  lectura, sin capacidades y con límites de recursos.
- Varias instancias independientes en el mismo host, emparejamiento con un
  comando y backup/restore del volumen.

## Procedencia

Este repositorio parte de
[ivan-cavero/Orca-Headless](https://github.com/ivan-cavero/Orca-Headless)
(commit `885c4f6dddad`, licencia MIT): de allí vienen el Dockerfile multi-stage
que extrae el AppImage con `unsquashfs` (sin FUSE), el usuario no root,
`entrypoint.sh`, el healthcheck y el script que imprime la URL de
emparejamiento. Su licencia y la de Orca están en [NOTICE](NOTICE). Este
proyecto **no** usa la imagen publicada por Orca-Headless: construye y publica
la suya.

No está afiliado a Orca, Stably ni Lovecast Inc.

## Modelo de aislamiento (y sus límites)

Qué te da el contenedor tal como viene en `compose.yaml`:

| Medida | Cómo |
| --- | --- |
| Usuario sin privilegios | `user: 1000:1000`, nunca root |
| Sin capacidades de Linux | `cap_drop: [ALL]` |
| Sin escalada (setuid, etc.) | `security_opt: no-new-privileges:true` |
| Raíz de solo lectura | `read_only: true`; solo escriben `/tmp` (tmpfs) y `/home/orca` (volumen) |
| Red propia | una red bridge por instancia (`orca-<NOMBRE>-net`) |
| Límites | `mem_limit`, `cpus`, `pids_limit` configurables en `.env` |
| Nada del host | ni socket de Docker ni rutas del host montadas por defecto |
| Puerto solo en local | se publica en `127.0.0.1` salvo que cambies `ORCA_BIND_IP` |

Límites que debes conocer:

- **Sin sandbox de Chromium.** Orca es una app Electron; dentro de un contenedor
  sin privilegios el sandbox de Chromium no puede inicializarse, así que se
  arranca con `--no-sandbox`. La barrera es el contenedor (namespaces, seccomp
  por defecto de Docker, sin capacidades), no el sandbox de Chromium. Activarlo
  exigiría `cap_add: SYS_ADMIN`, que es peor.
- **Los agentes ejecutan código.** Lo que lance Orca (Claude Code, Codex,
  scripts de tus repos) corre como uid 1000 con acceso a todo `/home/orca`:
  repos, tokens de agentes y claves de emparejamiento. El contenedor protege al
  host, no a los datos del propio volumen entre sí. Usa una instancia por
  contexto de confianza.
- **Salida a Internet abierta.** La red propia aísla de otros contenedores,
  pero el contenedor sale a Internet (los agentes lo necesitan). Si quieres
  filtrar la salida, hazlo en el host o con un proxy.
- **No expongas el puerto 6768 sin TLS.** `orca serve` escucha WebSocket plano
  (`ws://`), sin TLS. Orca autentica a los clientes con las claves del código de
  emparejamiento, pero un puerto abierto a Internet queda expuesto a escaneos,
  abuso y a cualquier fallo del propio servidor. No lo publiques en `0.0.0.0` en
  un host con IP pública: usa **Tailscale/WireGuard/VPN** (publica en la IP de
  esa interfaz) o un proxy inverso con TLS delante.
- El kernel es el del host: un contenedor no es una VM. Para aislamiento fuerte
  usa una VM dedicada o un runtime como gVisor/Kata.

## Arranque rápido

Requisitos: Docker con el plugin `compose`.

```sh
git clone https://github.com/srsergi0/orca-aislado.git
cd orca-aislado
cp .env.example .env
# Edita .env: como mínimo ORCA_BIND_IP y ORCA_PAIRING_ADDRESS (ver abajo).
docker compose up -d
make pair            # imprime la URL de emparejamiento
```

`.env` (todo opcional salvo la dirección de emparejamiento si te conectas
desde otra máquina):

| Variable | Por defecto | Qué es |
| --- | --- | --- |
| `ORCA_INSTANCE` | `main` | Nombre: contenedor `orca-main`, volumen `orca-main-home`, red `orca-main-net` |
| `ORCA_TAG` | `latest` | Variante de imagen: `latest`, `latest-agents`, `1.4.290`, `1.4.290-agents` |
| `ORCA_BIND_IP` | `127.0.0.1` | IP del host donde se publica el puerto (p. ej. tu IP de Tailscale) |
| `ORCA_HOST_PORT` | `6768` | Puerto del host |
| `ORCA_PAIRING_ADDRESS` | `127.0.0.1` | Dirección que se anuncia a los clientes (IP de Tailscale, DNS o URL de proxy) |
| `ORCA_MEM_LIMIT` / `ORCA_CPUS` / `ORCA_PIDS_LIMIT` | `4g` / `2` / `1024` | Límites de recursos |
| `ORCA_EXTRA_ARGS` | vacío | Flags extra para `orca serve` (p. ej. `--mobile-pairing`) |

Ejemplo con Tailscale (IP del host en la tailnet `100.64.1.20`):

```sh
ORCA_BIND_IP=100.64.1.20
ORCA_PAIRING_ADDRESS=100.64.1.20
```

### Dockge

`compose.yaml` es un único fichero autocontenido: crea un stack en Dockge,
pega `compose.yaml` y pon las variables de `.env.example` en el editor de `.env`
de Dockge. Las instancias de `instances/<NOMBRE>/` (ver más abajo) también son
stacks válidos.

## Emparejar

Orca imprime una URL `orca://pair?code=...` al arrancar. Para sacarla sin leer
logs:

```sh
make pair                 # instancia main
make pair NAME=trabajo    # otra instancia
scripts/pair.sh trabajo --raw   # solo la URL, para scripts
```

Desde la máquina cliente (con Orca instalado):

```sh
orca environment add --name servidor --pairing-code 'orca://pair?code=...'
orca environment list
```

O en la app: *Settings → Remote Orca Servers → Add Server* y pega la URL.

El código va dentro del log del contenedor (en el tmpfs `/tmp`), así que cambia
en cada reinicio; las parejas ya hechas se conservan en el volumen.

## Agentes (Claude Code, Codex, gh)

La imagen base no trae agentes. Hay dos formas de tenerlos:

1. **Variante publicada `-agents`** (Claude Code + Codex + gh, con Node 22):
   `ORCA_TAG=latest-agents` en `.env`.
2. **Build propio** eligiendo cuáles:

   ```sh
   docker build \
     --build-arg INSTALL_CLAUDE=true \
     --build-arg INSTALL_CODEX=false \
     --build-arg INSTALL_GH=true \
     -t orca-aislado:mio .
   ```

   Build args: `INSTALL_CLAUDE`, `INSTALL_CODEX`, `INSTALL_GH` (por defecto
   `false`), `NODE_VERSION` (22.x, solo se instala si pides Claude o Codex),
   `GH_VERSION`, `CLAUDE_CODE_VERSION`, `CODEX_VERSION` (por defecto `latest`).
   Node y gh se verifican contra los checksums que publican nodejs.org y
   cli/cli.

Los agentes se instalan en `/opt/agents`, que pertenece al usuario `orca`.
Para **actualizarlos** sin reconstruir la imagen:

```sh
docker exec -it orca-main npm install -g @anthropic-ai/claude-code@latest @openai/codex@latest
```

`npm install -g` escribe en `~/.local` (en el volumen; `NPM_CONFIG_PREFIX`), que
va antes que `/opt/agents/bin` en el `PATH`, así que funciona con la raíz en solo
lectura y sobrevive a reinicios. El auto-updater de Claude Code usa la misma
ruta. Para `gh`, deja un binario más nuevo en `/home/orca/.local/bin`. Las
credenciales de los agentes (`~/.claude`, `~/.codex`, `~/.config/gh`) también
viven en el volumen.

## Varias instancias

Cada instancia tiene su contenedor, volumen y red:

```sh
make new NAME=trabajo PORT=6770      # o: scripts/new-instance.sh trabajo 6770
# edita instances/trabajo/.env
docker compose --project-directory instances/trabajo up -d
make pair NAME=trabajo
```

Crea `instances/trabajo/{compose.yaml,.env}` con contenedor `orca-trabajo`,
volumen `orca-trabajo-home` y red `orca-trabajo-net`. La carpeta `instances/`
está en `.gitignore`.

## Backup y restore

El volumen `orca-<NOMBRE>-home` contiene todo: estado de Orca, parejas,
worktrees, repos y credenciales de agentes.

```sh
make backup NAME=main                 # -> backups/orca-main-home-AAAAMMDD-HHMMSS.tar.gz
scripts/backup.sh main /ruta/destino  # otro directorio

make restore NAME=main FILE=backups/orca-main-home-20261204-120000.tar.gz
scripts/restore.sh main backups/x.tar.gz --yes   # sin confirmación
```

- `backup.sh` para el contenedor durante la copia (para que sea consistente) y
  lo vuelve a arrancar; `ORCA_BACKUP_LIVE=1` copia en caliente sin pararlo.
- El tar se hace con un contenedor `alpine` efímero, sin red y con el volumen en
  solo lectura; conserva dueños y permisos.
- `restore.sh` **borra** el contenido actual del volumen y lo sustituye; crea el
  volumen si no existe (útil para migrar a otro host).
- El tar contiene secretos: guárdalo cifrado.

## Actualizaciones

- **Imagen:** el workflow [`update-orca`](.github/workflows/update-orca.yml)
  mira cada día la última release de `stablyai/orca`. Si en ghcr.io no existe
  aún la imagen con ese tag, genera `checksums/<versión>.sha256`, sube la
  versión por defecto del Dockerfile, construye amd64 y arm64, pasa la prueba de
  humo y publica `X.Y.Z`, `X.Y.Z-agents`, `latest` y `latest-agents`. También se
  puede lanzar a mano (*Actions → update-orca → Run workflow*).
- **Tu instancia:** `docker compose pull && docker compose up -d`. Para no
  moverte de versión sin querer, fija `ORCA_TAG=1.4.290` en vez de `latest`.

### Verificación del AppImage

El Dockerfile no extrae el AppImage si no pasa dos comprobaciones:

1. **sha256** contra `checksums/<versión>.sha256` de este repo. Lo rellena
   `scripts/update-checksums.sh` (y el workflow de actualización) con el digest
   que GitHub calcula para cada asset de la release.
2. **sha512** contra `latest-linux.yml` / `latest-linux-arm64.yml`, el
   manifiesto que publica stablyai en la propia release (las releases de Orca no
   traen un fichero de checksums para los AppImage, solo para
   `orca-server-*.tar.gz`).

Si falta el fichero de checksums o cualquiera de los dos no coincide, el build
falla.

### Construir en local

```sh
make build && make smoke                  # imagen base + prueba de humo
make build-agents && make smoke-agents    # con agentes
make checksums ORCA_VERSION=v1.4.291      # checksums de otra versión
```

`scripts/smoke-test.sh` arranca la imagen con el `compose.yaml` real (en un
puerto libre aleatorio, con nombres propios), espera a `healthy`, comprueba
el hardening y que sale la URL de emparejamiento, y lo borra todo al terminar.
Es la misma prueba que corre el CI en cada PR (sin publicar) y antes de cada
publicación.

## Siguiente paso: sidecar de Tailscale

Pendiente: un servicio `tailscale` opcional en el compose (con
`network_mode: service:tailscale` para Orca) para que cada instancia tenga su
propio nodo en la tailnet sin publicar ningún puerto en el host. Mientras tanto,
usa Tailscale en el host y `ORCA_BIND_IP` = IP de Tailscale.

## Licencia

MIT, ver [LICENSE](LICENSE). Atribuciones de Orca-Headless y Orca en
[NOTICE](NOTICE).
