# orca-aislado

Ejecuta el servidor headless de [Orca](https://github.com/stablyai/orca)
(**orcad**, `orca-ide serve`) dentro de un contenedor Docker endurecido, para
conectarte a él desde la app de Orca en un PC o desde Orca Mobile en el
teléfono.

- Usa el **paquete solo-servidor para Linux** que publica cada release de Orca
  (`orca-server-linux-{x64,arm64}.tar.gz`): orcad, su runtime de Node y el CLI
  `orca-ide`. Sin Electron, GTK, X11 ni Xvfb.
- Imagen propia: `ghcr.io/srsergi0/orca-aislado` (amd64 + arm64), con un tag por
  cada versión de Orca (`1.4.290`) y `latest`. Variante con agentes: `-agents`.
- Sigue las releases de Orca solo: un workflow diario construye, verifica y
  publica cada versión nueva (y reconstruye `-agents` con cada release nueva de
  whatsapp-mcp).
- La variante `-agents` trae Claude Code, Codex, gh y el
  [MCP de WhatsApp](#whatsapp-mcp) registrado en ambos agentes.
- El tarball se verifica con el `orca-server-sha256sums.txt` de la release.
- Un único `compose.yaml` apto para Dockge, con usuario no root, raíz de solo
  lectura, sin capacidades y con límites de recursos.
- Varias instancias independientes en el mismo host, emparejamiento (PC y
  móvil) con un comando y backup/restore del volumen.

## Procedencia

Este repositorio parte de
[ivan-cavero/Orca-Headless](https://github.com/ivan-cavero/Orca-Headless)
(commit `885c4f6dddad`, licencia MIT): de allí vienen la estructura del
Dockerfile multi-stage, el usuario no root, `entrypoint.sh`, el healthcheck y el
script que imprime la URL de emparejamiento. Orca-Headless empaqueta la app de
escritorio (AppImage + Xvfb); este proyecto la ha sustituido por el servidor
solo-Linux oficial. Su licencia y la de Orca están en [NOTICE](NOTICE). Este
proyecto **no** usa la imagen publicada por Orca-Headless: construye y publica
la suya.

No está afiliado a Orca, Stably ni Lovecast Inc.

## Qué no incluye el modo solo-servidor

Es una limitación oficial de Orca, no de esta imagen: un servidor instalado sin
la app de escritorio **no tiene paneles de navegador, dictado ni cliente web
emparejado**, porque vienen con la app de escritorio. Terminales, agentes,
worktrees, repos y sesiones funcionan igual.

## Modelo de aislamiento (y sus límites)

Qué te da el contenedor tal como viene en `compose.yaml`:

| Medida | Cómo |
| --- | --- |
| Usuario sin privilegios | `user: 1000:1000`, nunca root |
| Sin capacidades de Linux | `cap_drop: [ALL]` |
| Sin escalada (setuid, etc.) | `security_opt: no-new-privileges:true` |
| Raíz de solo lectura | `read_only: true`; solo escriben `/tmp` (tmpfs) y `/home/orca` (volumen). orcad arranca desde un espejo en `/tmp/orca-server` (enlaces a `/opt/orca-server` más sus puntos de entrada copiados, ~26 MB) porque necesita poder escribir en su directorio de instalación |
| Red propia | una red bridge por instancia (`orca-<NOMBRE>-net`) |
| Límites | `mem_limit`, `cpus`, `pids_limit` configurables en `.env` |
| Nada del host | ni socket de Docker ni rutas del host montadas por defecto |
| Puerto solo en local | se publica en `127.0.0.1` salvo que cambies `ORCA_BIND_IP` |
| Init | `tini` como PID 1 (recoge zombis de terminales y agentes) |

Límites que debes conocer:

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
  abuso y a cualquier fallo del propio servidor. La propia documentación de Orca
  pide no reenviar el puerto a Internet. No lo publiques en `0.0.0.0` en un host
  con IP pública: usa **Tailscale/WireGuard/VPN** (publica en la IP de esa
  interfaz) o un proxy inverso con TLS delante.
- El kernel es el del host: un contenedor no es una VM. Para aislamiento fuerte
  usa una VM dedicada o un runtime como gVisor/Kata (ver [gVisor](#gvisor-opcional)).

## Arranque rápido

Requisitos: Docker con el plugin `compose`.

```sh
git clone https://github.com/srsergi0/orca-aislado.git
cd orca-aislado
cp .env.example .env
# Edita .env: como mínimo ORCA_BIND_IP y ORCA_PAIRING_ADDRESS (ver abajo).
docker compose up -d
make pair            # enlace para la app de escritorio / CLI
make pair MOBILE=1   # QR y enlace para Orca Mobile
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
| `ORCA_EXTRA_ARGS` | vacío | Flags extra para `orca-ide serve` (p. ej. `--mobile-pairing`) |

Configuración recomendada con Tailscale en el host (IP del host en la tailnet
`100.64.1.20`), válida para PC y móvil:

```sh
ORCA_BIND_IP=100.64.1.20
ORCA_PAIRING_ADDRESS=100.64.1.20
```

Así el puerto solo existe en la interfaz de Tailscale: ni en la IP pública ni
en la LAN.

### Dockge

`compose.yaml` es un único fichero autocontenido: crea un stack en Dockge,
pega `compose.yaml` y pon las variables de `.env.example` en el editor de `.env`
de Dockge. Las instancias de `instances/<NOMBRE>/` (ver más abajo) también son
stacks válidos.

## Emparejar

`make pair` usa `orca-ide pair` contra el orcad que ya está corriendo: no hay
que leer logs ni reiniciar nada, y los clientes ya emparejados siguen
conectados. La dirección por defecto es `ORCA_PAIRING_ADDRESS:ORCA_HOST_PORT`.

```sh
make pair                                # instancia main, enlace para un PC
make pair NAME=trabajo                   # otra instancia
make pair MOBILE=1                       # QR + enlace para Orca Mobile
make pair MOBILE=1 ADDRESS=100.64.1.20:6768   # otra dirección
scripts/pair.sh trabajo --raw            # solo la URL, para scripts
```

Un enlace sin usar se reutiliza hasta que alguien lo usa; después
`make pair` genera otro. Trata el enlace como una contraseña.

### Desde un PC

En la máquina cliente (con Orca instalado y en la misma tailnet):

```sh
orca environment add --name servidor --pairing-code 'orca://pair?code=...'
orca environment list
```

O en la app: *Settings → Remote Orca Servers → Add Server* y pega el enlace.

### Desde el teléfono (Orca Mobile)

1. El teléfono tiene que estar en la **misma tailnet** que el host (app de
   Tailscale con la misma cuenta). El emparejamiento móvil de Orca solo
   funciona por LAN/tailnet.
2. En el host: `make pair MOBILE=1`.
3. En Orca Mobile: *Pair*, escanea el QR de la terminal o pega el enlace.

Notas:

- Dentro del contenedor orcad escucha en todas las interfaces, que es lo que
  exige el emparejamiento móvil (`--mobile-pairing` / `orca pair --mobile` no
  funcionan con `--bind` a una IP concreta). Lo que limita quién llega es
  `ports:` en el compose: publica el puerto **solo en la IP de Tailscale**
  (`ORCA_BIND_IP`).
- Alternativa: `ORCA_EXTRA_ARGS=--mobile-pairing` hace que el enlace que se
  imprime al arrancar sea móvil en vez de para escritorio (uno u otro, no
  ambos). Con `make pair MOBILE=1` no hace falta.

## Agentes (Claude Code, Codex, gh)

La imagen base no trae agentes. Hay dos formas de tenerlos:

1. **Variante publicada `-agents`** (Claude Code + Codex + gh, con Node 22, y
   el [MCP de WhatsApp](#whatsapp-mcp) ya registrado):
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
   El Node que trae orcad (v24) no incluye npm, por eso se instala Node 22
   aparte. Node y gh se verifican contra los checksums que publican nodejs.org
   y cli/cli.

Los agentes se instalan en `/opt/agents`, que pertenece al usuario `orca`.
Para **actualizarlos** sin reconstruir la imagen:

```sh
docker exec -it orca-main npm install -g @anthropic-ai/claude-code@latest @openai/codex@latest
```

`npm install -g` escribe en `~/.local` (en el volumen; `NPM_CONFIG_PREFIX`), que
va antes que `/opt/agents/bin` en el `PATH`, así que funciona con la raíz en solo
lectura y sobrevive a reinicios. El auto-updater de Claude Code usa la misma
ruta. Para `gh`, deja un binario más nuevo en `/home/orca/.local/bin`. El
mismo `PATH` se aplica en las shells de login (las terminales que abre Orca)
vía `/etc/profile.d/orca-path.sh`, porque `/etc/profile` lo reinicia. Las
credenciales de los agentes (`~/.claude`, `~/.codex`, `~/.config/gh`) también
viven en el volumen. Para cuentas gestionadas por Orca:
`docker exec -it orca-main orca-ide account add --agent claude`.

## WhatsApp MCP

La variante `-agents` trae instalado el servidor MCP de WhatsApp
[srsergi0/whatsapp-mcp](https://github.com/srsergi0/whatsapp-mcp) (servidor MCP
en Bun + TypeScript y puente en Go con whatsmeow), ya registrado en Claude Code
y Codex. Con él los agentes pueden leer y enviar mensajes, gestionar grupos,
etc. ([herramientas](https://github.com/srsergi0/whatsapp-mcp/blob/main/docs/FUNCTIONS.md)).

**Qué hay en la imagen:**

| Qué | Dónde |
| --- | --- |
| Código de whatsapp-mcp (tag de la release, no `main`) + dependencias de Bun | `/opt/whatsapp-mcp` (root, solo lectura) |
| Bridge y proxy precompilados de la release | `/opt/whatsapp-mcp/whatsapp-bridge/` |
| Bun (fijado, `>= 1.4.4`) | `/opt/bun/bin/bun`, en el `PATH` también de las shells de login |
| Lanzador del MCP (el comando que se registra) | `/usr/local/bin/whatsapp-mcp` |
| Vinculación desde terminal | `/usr/local/bin/whatsapp-pair` |
| Versión instalada | `/opt/whatsapp-mcp/IMAGE_VERSION` y etiqueta `io.github.srsergi0.whatsapp-mcp.version` |

**Lo que escribe va al volumen.** La raíz es de solo lectura, así que la sesión
de WhatsApp (claves del dispositivo vinculado), las bases de datos de
mensajes, el token y el puerto de la API local y `bridge.log` viven en
`/home/orca/.local/share/whatsapp-mcp/` (`store/` y `bridge.log`). La imagen
enlaza ahí `whatsapp-bridge/store` y `whatsapp-bridge/bridge.log`, y el lanzador
exporta `WHATSAPP_STORE_DIR`. Sobrevive a reinicios y a actualizaciones de la
imagen, y entra en `make backup`. **Contiene la sesión de tu WhatsApp:** quien
tenga el volumen (o un backup) puede leer y enviar mensajes en tu nombre.

**Registro en los agentes.** La config de Claude Code (`~/.claude.json`) y Codex
(`~/.codex/config.toml`) vive en el volumen, así que el entrypoint registra el
MCP en el primer arranque, como `whatsapp` y con comando
`/usr/local/bin/whatsapp-mcp`:

- Si ya existe un servidor MCP con ese nombre, no lo toca.
- Lo registra una sola vez (deja una marca `.registered-claude` /
  `.registered-codex` en `~/.local/share/whatsapp-mcp/`): si lo quitas con
  `claude mcp remove whatsapp` no vuelve a aparecer al reiniciar.
- Para no registrarlo, o con otro nombre, añade al `environment:` del compose
  `WHATSAPP_MCP_AUTOREGISTER: "false"` o `WHATSAPP_MCP_NAME: "otro"`.

Comprueba que está: `claude mcp list` (debe salir `whatsapp: /usr/local/bin/whatsapp-mcp - ✔ Connected`)
o `codex mcp list`.

### Vincular el teléfono

Desde una terminal de Orca en el servidor (o `docker exec -it orca-main bash -l`):

```sh
whatsapp-pair                # muestra un QR en la terminal
whatsapp-pair 34600111222    # o un código de 8 dígitos para ese número
```

- **QR:** en el teléfono, *WhatsApp → Dispositivos vinculados → Vincular un
  dispositivo* y escanea el QR de la terminal. Si la terminal es estrecha y el
  QR sale cortado, agrándala o usa el código.
- **Código:** *WhatsApp → Dispositivos vinculados → Vincular un dispositivo →
  Vincular con el número de teléfono* e introduce el código. El número va en
  formato internacional sin `+` ni espacios.

`whatsapp-pair` para antes el bridge que el MCP hubiera arrancado en segundo
plano (no pueden usar el store a la vez) y arranca el bridge en primer plano.
Cuando el teléfono confirme la vinculación, sal con **Ctrl+C**: el MCP vuelve a
arrancar el bridge en cuanto un agente lo usa. También se puede vincular desde
el chat del agente con la herramienta `session_pair` (`phone="34600111222"`) y
comprobarlo con `session_status` (`connected: true`, `logged_in: true`).

### Actualizar

El auto-updater de whatsapp-mcp está desactivado (`WHATSAPP_AUTO_UPDATE=0`):
reescribe el código y los binarios en su sitio y `/opt` es de solo lectura. La
herramienta `session_update` tampoco puede instalar nada. Se actualiza con la
imagen: el workflow diario reconstruye y vuelve a publicar `X.Y.Z-agents` y
`latest-agents` cuando hay una release nueva de whatsapp-mcp (además de cuando
la hay de Orca), así que basta `docker compose pull && docker compose up -d`.
La sesión de WhatsApp se conserva.

### Build propio

```sh
make build-agents                                # última release de whatsapp-mcp
make build-agents WHATSAPP_MCP_VERSION=v0.4.0    # una concreta
```

Build args: `INSTALL_WHATSAPP_MCP` (`false` por defecto; el CI lo activa en
`-agents`), `WHATSAPP_MCP_VERSION` (`latest` por defecto o `vX.Y.Z`) y
`BUN_VERSION`. Con `latest`, el Dockerfile resuelve la última release con la API
de GitHub; `make` y el CI la resuelven antes para pasar un tag concreto, porque
con el literal `latest` la caché de capas de Docker reutilizaría la versión
anterior (con `docker build` a mano, pasa la versión o usa `--no-cache`).

El build replica los pasos de `scripts/install.sh` de whatsapp-mcp sin
ejecutarlo: baja el código fuente del tag de la release, el
`whatsapp-mcp-bridge-linux-<arch>.tar.gz` verificado con su `checksums.txt`, Bun
verificado con el `SHASUMS256.txt` de oven-sh/bun, y `bun install
--frozen-lockfile --production`. El código fuente (tarball del tag) no tiene
checksum publicado: se confía en GitHub igual que con `git clone`.

**Por qué no va en la imagen base:** el MCP solo sirve con un agente que lo
use, y la base no trae ninguno. Añadiría ~145 MB (Bun ~100 MB, bridge y proxy
~23 MB, código y dependencias ~17 MB) que no aportan nada sin Claude Code o Codex. Un
build propio de la base puede activarlo con `INSTALL_WHATSAPP_MCP=true`.

## Varias instancias

Cada instancia tiene su contenedor, volumen y red:

```sh
make new NAME=trabajo PORT=6770      # o: scripts/new-instance.sh trabajo 6770
# edita instances/trabajo/.env
docker compose --project-directory instances/trabajo up -d
make pair NAME=trabajo
```

Crea `instances/trabajo/{compose.yaml,.env}` (y el complemento de gVisor,
`compose.gvisor.yaml` + `gvisor/resolv.conf`) con contenedor `orca-trabajo`,
volumen `orca-trabajo-home` y red `orca-trabajo-net`. La carpeta `instances/`
está en `.gitignore`.

## gVisor (opcional)

[gVisor](https://gvisor.dev) (`runsc`) intercepta las llamadas al sistema del
contenedor con un kernel en espacio de usuario: lo que ejecuten los agentes ya
no habla directamente con el kernel del host. Es opcional; por defecto se usa
`runc`, el runtime normal de Docker.

**1. Instalar gVisor en el host** (Debian/Ubuntu; ver
[la guía oficial](https://gvisor.dev/docs/user_guide/install/)):

```sh
curl -fsSL https://gvisor.dev/archive.key | sudo gpg --dearmor -o /usr/share/keyrings/gvisor-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/gvisor-archive-keyring.gpg] https://storage.googleapis.com/gvisor/releases release main" \
  | sudo tee /etc/apt/sources.list.d/gvisor.list
sudo apt-get update && sudo apt-get install -y runsc
sudo runsc install            # registra "runsc" en /etc/docker/daemon.json
sudo systemctl restart docker
docker run --rm --runtime=runsc hello-world
```

**2. Activarlo en el `.env`** (de la raíz o de `instances/NOMBRE/`; Dockge
también respeta `COMPOSE_FILE`):

```sh
ORCA_RUNTIME=runsc
COMPOSE_FILE=compose.yaml:compose.gvisor.yaml
```

y `docker compose up -d` (recrea el contenedor; el volumen no se toca).

**Por qué hace falta `compose.gvisor.yaml` (DNS).** En una red bridge propia
(la de cada instancia), Docker resuelve nombres con su DNS interno en
`127.0.0.11`, que bajo gVisor no responde: todo acaba en
`getaddrinfo EAI_AGAIN` (git, npm, los agentes). Poner `dns:` en el compose no
basta, porque Docker sigue escribiendo `127.0.0.11` en `/etc/resolv.conf`.
`compose.gvisor.yaml` monta en su lugar `gvisor/resolv.conf` (1.1.1.1 y
9.9.9.9) en solo lectura. Edítalo para usar otros servidores, o apunta
`ORCA_RESOLV_CONF` a otro fichero. Efecto secundario: sin el DNS de Docker no
se resuelven nombres de otros contenedores, que aquí no hace falta.

**Kata Containers** da una VM ligera por contenedor, pero necesita KVM
(`/dev/kvm`): en un VPS solo funciona si el proveedor expone virtualización
anidada. gVisor no necesita KVM (usa `systrap` por defecto).

El CI usa `runc`. Para probar gVisor en un host con `runsc`:
`SMOKE_RUNTIME=runsc scripts/smoke-test.sh IMAGEN:TAG` (comprueba además que
corre con runsc y que resuelve DNS).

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

orcad **no se actualiza solo** y los clientes emparejados (PC o móvil) **no
pueden actualizarlo**: se actualiza cambiando la imagen.

- **Tu instancia:** `docker compose pull && docker compose up -d`. Si fijaste
  una versión (`ORCA_TAG=1.4.290`), cámbiala por la nueva. Si un cliente avisa
  de versión de protocolo incompatible, actualiza la imagen (y la app del
  cliente).
- **Imagen:** el workflow [`update-orca`](.github/workflows/update-orca.yml)
  mira cada día la última release de `stablyai/orca`. Si en ghcr.io no existe
  aún la imagen con ese tag, sube la versión por defecto del Dockerfile,
  construye amd64 y arm64, pasa la prueba de humo y publica `X.Y.Z`,
  `X.Y.Z-agents`, `latest` y `latest-agents`. También mira la última release de
  `srsergi0/whatsapp-mcp`: si la imagen `-agents` publicada trae otra versión
  (etiqueta `io.github.srsergi0.whatsapp-mcp.version`), reconstruye y vuelve a
  publicar los mismos tags. También se puede lanzar a mano
  (*Actions → update-orca → Run workflow*).

### Verificación del servidor

El Dockerfile descarga `orca-server-linux-<arch>.tar.gz` y
`orca-server-sha256sums.txt` de la release y comprueba el sha256 con
`sha256sum --check --strict`. Si el fichero de checksums no tiene entrada para
el tarball o el hash no coincide, el build falla. Ambos vienen de la misma
release de GitHub, así que esto protege contra descargas corruptas o
manipuladas en tránsito, no contra una release comprometida en origen.

### Construir en local

```sh
make build && make smoke                  # imagen base + prueba de humo
make build-agents && make smoke-agents    # con agentes
make build ORCA_VERSION=v1.4.291          # otra versión de Orca
```

`scripts/smoke-test.sh` arranca la imagen con el `compose.yaml` real (en un
puerto libre aleatorio, con nombres propios), espera a `healthy`, comprueba el
hardening, que sale la URL de emparejamiento y que `orca-ide pair` (escritorio y
`--mobile`) genera enlace, y lo borra todo al terminar. Es la misma prueba que
corre el CI en cada PR (sin publicar) y antes de cada publicación.

## Siguiente paso: sidecar de Tailscale

Pendiente: un servicio `tailscale` opcional en el compose (con
`network_mode: service:tailscale` para Orca) para que cada instancia tenga su
propio nodo en la tailnet sin publicar ningún puerto en el host. Mientras tanto,
usa Tailscale en el host y `ORCA_BIND_IP` = IP de Tailscale.

## Licencia

MIT, ver [LICENSE](LICENSE). Atribuciones de Orca-Headless y Orca en
[NOTICE](NOTICE).
