# CLAUDE.md

Scripts para instalar y actualizar [pgs](https://github.com/picosh/pico) (hosting de estáticos por SSH) en un LXC de Proxmox, con el formato de community-scripts, más el cliente `pgs-deploy`. La documentación de usuario está en `README.md` (incluye el changelog).

## Ficheros

| Fichero | Dónde corre | Para qué |
| --- | --- | --- |
| `ct/pgs.sh` | Host Proxmox (crear LXC) y dentro del LXC (`update`) | Script `ct/` del engine. Contiene `update_script` y `pgs_check_release` |
| `install/pgs-install.sh` | Dentro del LXC, solo en la instalación | Script `install/`: compila pgs, crea servicio, `pgs.env` y `pgs-user` |
| `pgs-deploy` | Equipo del usuario (`~/.local/bin/pgs-deploy` es un enlace a este fichero) | Cliente estilo surge: publicar, `ls`, `rm` |

`ct/` e `install/` son las rutas que espera el engine: no moverlos. `pgs-deploy` se queda en la raíz porque `~/.local/bin/pgs-deploy` enlaza a esa ruta.

Repo público: <https://github.com/asiercamara/pgs.sh-install> (rama `main`). URL para el engine: `https://raw.githubusercontent.com/asiercamara/pgs.sh-install/main`. Tiene que seguir siendo público (el engine descarga sin autenticación) y **un push a `main` es lo que ejecutará el próximo `update`** de los LXC que apunten al repo: no hacer push de cambios sin probar.

## Convenciones

- README y respuestas en español; comentarios y mensajes de los scripts en inglés (como upstream).
- Comandos para la terminal del usuario en sintaxis fish. Los del host Proxmox y del LXC son bash (sus shells).
- Cambios en el comportamiento: añadir entrada al changelog del README con la fecha.

## Engine (community-scripts/core)

El engine se descarga en cada ejecución desde `https://raw.githubusercontent.com/community-scripts/core/main`; no hay copia local. Para estudiarlo, bajar los ficheros al scratchpad (`core/build.func`, `core/core.func`, `lib/forge.func`, `lib/runtime.func`, `lxc/install.func`, `ui/menu.func`, `misc/update.sh`).

Datos verificados en el código actual:

- **Dos raíces:** `COMMUNITY_SCRIPTS_CORE_URL` (engine) y `COMMUNITY_SCRIPTS_URL` (scripts `ct/`, `install/`).
- **`/usr/bin/update`** lo genera `write_update_entrypoint` (`core/core.func`) con `COMMUNITY_SCRIPTS_URL` grabado como `export`. Baja `misc/update.sh`, que consulta `community-scripts.org/api/update-info` y luego ejecuta `${COMMUNITY_SCRIPTS_URL}/ct/pgs.sh`. `migrate_update_entrypoint` no reescribe la URL si el fichero ya tiene el formato actual.
- **`fetch_and_deploy_gh_tag`** escribe `~/.<app>` justo tras descomprimir, antes de compilar. Por eso `update_script` restaura la versión anterior en `~/.pgs` y solo escribe la nueva al final, tras la comprobación HTTP.
- **`catch_errors`** activa `set -Ee -o pipefail` y una trampa ERR. **`$STD`** (`silent`) devuelve el código del comando y, al terminar, deja `set -Eeuo pipefail` (incluye `-u`): toda variable usada después debe estar definida.
- **`get_latest_github_release repo false`** devuelve el `tag_name` de `releases/latest` sin quitar la `v`.
- **Fallo conocido del engine:** Esc en el menú de `update` (`ui/menu.func`, `start()`) aborta con `✖️ in line 1209 ... whiptail`. No es nuestro y no hace daño.

## Versiones de pgs

Se sigue `releases/latest` de `picosh/pico`, no los tags. Upstream tuvo tags con fecha (`v2026.08.24.1`, `v2026.08.30.1`) entre `v4.0.4` y `v4.1.0`; no son releases y `sort -V` los pone por encima de cualquier `v4.x`. No volver a filtrar por prefijo de tag. Compilación: `go build ./cmd/pgs/standalone` con la versión de Go del `go.mod` (`setup_go` resuelve `1.27` a la última patch).

## Instalación real

- LXC **120** (`pgs`), IP `192.0.2.120`, HTTP `:3000` detrás de Nginx Proxy Manager y Cloudflare, SSH de subida `:2222`. Dominio `example.com`, usuario pgs `x`. NPM reescribe `Host` para quitar el prefijo `x-`, así que las URLs que imprime pgs con `x-` son correctas.
- Instalado con `file://` desde `/home/<usuario>/pgs` del host; después `/usr/bin/update` se apuntó a `file:///usr/local/share/pgs-scripts` (copia de `pgs.sh` dentro del LXC). El 2026-11-08 se publicó el repo para pasar `update` a la URL de GitHub (README, "Pasar una instalación `file://` a este repo"); confirmar con el usuario si ya lo aplicó (`pct exec 120 -- grep COMMUNITY_SCRIPTS_URL /usr/bin/update`). Mientras siga en `file://`, los cambios se despliegan con `scp ct/pgs.sh` al host + `pct push 120 /home/<usuario>/pgs/ct/pgs.sh /usr/local/share/pgs-scripts/ct/pgs.sh`.
- Versión instalada: `v4.1.2` (actualizado el 2026-11-08 desde `v2026.08.30.1`).
- En el host aparecen snapshots `Update_AAAAMMDD_HHMMSS` del LXC de origen desconocido (no son del engine ni de `pgs.sh`).

## Cómo probar

- Sintaxis: `bash -n ct/pgs.sh install/pgs-install.sh`.
- Lógica que depende del engine: cargar `lib/forge.func` del scratchpad con stubs de `msg_*` y `ensure_dependencies`, extraer la función con `sed`/`eval` y ejecutarla con `HOME` en el scratchpad (así se probó `pgs_check_release` contra la API real).
- Extremo a extremo desde el equipo: `pgs-deploy <dir> <nombre>`, `curl` a `https://<nombre>.example.com`, `pgs-deploy rm <nombre>` (pide confirmación; `echo y |`). Tras borrar, la caché de pgs (600 s) puede servir un 200 un momento.
- `update` dentro del LXC no se puede lanzar desde aquí; pedir al usuario la salida.
