# pgs para Proxmox (estilo community-scripts)

[pgs](https://github.com/picosh/pico) es un hosting de estáticos al estilo surge.sh: subes una carpeta por `rsync`/`scp`/`sftp` y queda publicada en `https://<usuario>-<proyecto>.<dominio>`. No hay builds ni contenedores por sitio: es un binario Go que guarda ficheros en disco y metadatos en SQLite.

Estos scripts siguen el formato actual de [community-scripts](https://github.com/community-scripts/ProxmoxVE) (engine en `community-scripts/core`):

```
ct/pgs.sh                 # se ejecuta en el host Proxmox: crea el LXC y gestiona `update`
install/pgs-install.sh    # se ejecuta dentro del LXC: compila e instala pgs
pgs-deploy                # cliente para tu equipo: sube, lista y borra sitios (estilo `surge`)
```

`ct/` e `install/` siguen la estructura que espera el engine; no cambies esas rutas.

> **Valores de ejemplo.** En todo el README, `example.com` es tu dominio, `192.0.2.120` la IP del LXC, `192.0.2.1` el gateway, `120` el ID del contenedor y `x` el usuario de pgs. Sustitúyelos por los tuyos. Para `pgs-deploy`, pon tu dominio en `~/.config/pgs-deploy.conf` (ver "`pgs-deploy`: cliente estilo surge").

## Qué instala

| Ruta / puerto | Contenido |
| --- | --- |
| `/opt/pgs` | Código fuente de la release instalada + binario `pgs` (se reemplaza entero en cada update) |
| `/opt/pgs.old` | La versión anterior, tras un update. Se conserva hasta el siguiente para volver atrás a mano |
| `/root/.pgs` | Versión instalada (p. ej. `v4.1.2`). `update` la compara con la última release |
| `/var/lib/pgs/` | `storage/` (sitios), `pgs.sqlite3`, `ssh_data/` (clave de host SSH), `backups/` |
| `/etc/pgs/pgs.env` | Configuración (`PGS_DOMAIN`, puertos, rutas) |
| `/usr/local/bin/pgs-user` | Gestión de usuarios y cuotas |
| `:3000` | HTTP, lo que publica Nginx Proxy Manager |
| `:2222` | SSH de subida (rsync/scp/sftp) y comandos de gestión |
| `:9222` | Métricas Prometheus, desactivadas por defecto (`PGS_PROM_PORT=` vacío). Si las activas, escuchan en todas las interfaces y sin autenticación |

- **Servicio:** `pgs.service`, que corre como el usuario de sistema `pgs` con `NoNewPrivileges`, `ProtectSystem=strict` (solo escribe en `/var/lib/pgs`), `ProtectHome` y `PrivateTmp`. Si en tu entorno el servicio no arrancara por estas opciones, quítalas de `pgs-install.sh` y mira `journalctl -u pgs`.
- **Recursos del LXC:** por defecto 2 vCPU, 2 GB de RAM y 8 GB de disco, porque compilar pgs pide memoria. En reposo consume muy poco, pero cada `update` vuelve a compilar.
- **Versiones:** se sigue la última *release* de GitHub de `picosh/pico` (`vX.Y.Z`), no el tag más reciente. Entre agosto y octubre de 2026 upstream publicó unos tags con fecha (`v2026.08.24.1`, `v2026.08.30.1`) y luego volvió a semver (`v4.1.x`); esos tags no son releases y, ordenados por versión, quedarían por encima de cualquier `v4.x`.

## Instalar desde este repo

El repo es público en GitHub ([asiercamara/pgs.sh-install](https://github.com/asiercamara/pgs.sh-install)) y el engine descarga de ahí `ct/pgs.sh` e `install/pgs-install.sh`. Tiene que seguir siendo público: el engine descarga sin autenticación y GitHub responde 404 a un repo privado. En el host Proxmox, como root (`su -`):

```bash
export COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/asiercamara/pgs.sh-install/main

var_ctid=120 var_net=192.0.2.120/24 var_gateway=192.0.2.1 var_brg=vmbr0 \
  bash -c "$(curl -fsSL "$COMMUNITY_SCRIPTS_URL/ct/pgs.sh")"
```

Elige **Default** en el menú; las variables `var_*` ya fijan ID, IP, gateway y bridge. La URL queda grabada en `/usr/bin/update` dentro del LXC, así que `update` descarga siempre el `ct/pgs.sh` de `main`: **cada push a `main` es lo que ejecutará el próximo `update`**. Prueba los cambios antes de subirlos (ver "Sin repo público" para probar con copias locales).

Con un fork o en GitLab, cambia la URL: `https://raw.githubusercontent.com/<usuario>/<repo>/main` o `https://<tu-gitlab>/<grupo>/<repo>/-/raw/main`.

- **ID ocupado:** si el 120 ya está en uso, el engine coge el siguiente libre y solo muestra un aviso. Compruébalo antes con `pct status 120`.
- **Sin `COMMUNITY_SCRIPTS_URL`:** el engine buscaría `install/pgs-install.sh` en el repo upstream y fallaría.
- **Dominio:** la instalación lo pide (por ejemplo `example.com`) y es obligatorio: si lo dejas vacío, la instalación se detiene. Si la variable `PGS_DOMAIN` ya existe en el entorno del instalador, no pregunta. Tiene que coincidir con el Proxy Host de NPM.

### Sin repo público: copiar los ficheros por SSH

Alternativa que no descarga nada de GitHub: sirve para un fork privado o para probar cambios antes de hacer push. Se ha probado con el engine actual. Desde tu equipo, en la carpeta del proyecto:

```bash
ssh <usuario>@<proxmox> 'mkdir -p ~/pgs/ct ~/pgs/install'
scp ct/pgs.sh <usuario>@<proxmox>:pgs/ct/pgs.sh
scp install/pgs-install.sh <usuario>@<proxmox>:pgs/install/pgs-install.sh
```

En el host Proxmox, con una sesión **root de verdad** (`su -`; el engine rechazó la ejecución a través de `sudo`), y dentro de `script` para conservar la salida aunque la terminal se borre:

```bash
script -q -c 'env COMMUNITY_SCRIPTS_URL="file:///home/<usuario>/pgs" var_ctid=120 var_net=192.0.2.120/24 var_gateway=192.0.2.1 var_brg=vmbr0 bash /home/<usuario>/pgs/ct/pgs.sh' /root/pgs-install.log
```

No uses `| tee`: rompe el menú. Elige **Default** y escribe el dominio cuando lo pregunte. Si algo falla, el registro queda en `/root/pgs-install.log`.

**`update` no funciona tal cual con `file://`.** El engine graba `COMMUNITY_SCRIPTS_URL` en `/usr/bin/update` dentro del LXC, y `update` se ejecuta dentro del contenedor, que no ve la carpeta del host. El resultado es `No update script found for 'pgs' (file:///home/<usuario>/pgs/ct/pgs.sh)`. Para arreglarlo, copia el script dentro del LXC y apunta `update` ahí (en el host, como root):

```bash
pct exec 120 -- mkdir -p /usr/local/share/pgs-scripts/ct
pct push 120 /home/<usuario>/pgs/ct/pgs.sh /usr/local/share/pgs-scripts/ct/pgs.sh
pct exec 120 -- sed -i 's|^export COMMUNITY_SCRIPTS_URL=.*|export COMMUNITY_SCRIPTS_URL="file:///usr/local/share/pgs-scripts"|' /usr/bin/update
```

El engine conserva esa URL en los updates siguientes. Si cambias `pgs.sh`, cópialo de nuevo (desde tu equipo y luego en el host):

```bash
scp ct/pgs.sh <usuario>@<proxmox>:pgs/ct/pgs.sh
pct push 120 /home/<usuario>/pgs/ct/pgs.sh /usr/local/share/pgs-scripts/ct/pgs.sh
```

### Pasar una instalación `file://` a este repo

Así `update` descarga `ct/pgs.sh` de GitHub y ya no hace falta el `pct push`. Solo funciona mientras el repo sea público; con un repo privado, `update` daría `No update script found`. En el host, como root:

```bash
pct exec 120 -- sed -i 's|^export COMMUNITY_SCRIPTS_URL=.*|export COMMUNITY_SCRIPTS_URL="https://raw.githubusercontent.com/asiercamara/pgs.sh-install/main"|' /usr/bin/update
pct exec 120 -- grep COMMUNITY_SCRIPTS_URL /usr/bin/update
pct exec 120 -- rm -rf /usr/local/share/pgs-scripts
```

Después, `update` dentro del LXC tiene que terminar en `No update available` o `Updated successfully!`.

## Actualizar

Instalando desde este repo, la URL ya queda grabada en `/usr/bin/update` dentro del LXC; con `file://`, aplica antes uno de los arreglos de la sección anterior. Para actualizar, entra en el contenedor y ejecuta `update`, igual que con los scripts oficiales:

```bash
pct enter 120
update
```

En el menú elige **1 (Silent)** o **2 (Verbose)**. Para cancelar usa la opción **3**, no Esc (ver "Mensajes conocidos").

### Qué hace `update`

1. **Comprueba la versión:** compara `/root/.pgs` con la última *release* de GitHub (`https://api.github.com/repos/picosh/pico/releases/latest`). Si coinciden, termina con `No update available`.
2. **Compila sin tocar el servicio:** descarga el código en `/opt/pgs.new`, instala la versión de Go que pide su `go.mod` y compila ahí, con pgs todavía en marcha. Si la compilación falla, se borra `/opt/pgs.new` y la versión actual sigue intacta. Las cachés de Go se borran siempre, compile o no.
3. **Backup:** para el servicio y copia la base de datos a `/var/lib/pgs/backups/pgs-AAAAMMDD-HHMMSS.sqlite3`. Se guardan los 5 últimos. Si el backup falla (disco lleno, por ejemplo), vuelve a arrancar el servicio y aborta.
4. **Cambio:** `/opt/pgs` pasa a `/opt/pgs.old` y `/opt/pgs.new` a `/opt/pgs`. Arranca el servicio.
5. **Comprobación:** espera hasta 20 s a que pgs responda por HTTP en `PGS_WEB_PORT` (de `/etc/pgs/pgs.env`, 3000 por defecto). Si no responde, vuelve solo a la versión anterior.
6. **Registro:** solo cuando el servicio nuevo responde se escribe la versión nueva en `/root/.pgs`. Si algo falla antes, `/root/.pgs` conserva la anterior y el siguiente `update` lo vuelve a intentar.

Los sitios, la base de datos y la clave de host SSH están fuera de `/opt/pgs`, así que el update no los toca.

Limitación: el update solo actualiza pgs. El servicio systemd y `pgs-user` se generan en la instalación; si cambias esos ficheros en el script, hay que copiarlos a mano en el LXC.

Para ver qué versión hay instalada y cuál es la última:

```bash
cat ~/.pgs
curl -fsSL https://api.github.com/repos/picosh/pico/releases/latest | jq -r .tag_name
```

### Rollback

De más automático a más manual:

1. **Automático:** si la versión nueva no responde tras el update, el script vuelve solo a la anterior y muestra `did not start - rolled back to ...`.
2. **Manual, si se actualizó bien pero luego da problemas** (dentro del LXC). El `echo` hace que `update` vuelva a ofrecer la versión nueva más adelante; omítelo si no quieres que la ofrezca:

   ```bash
   systemctl stop pgs
   mv /opt/pgs /opt/pgs.bad
   mv /opt/pgs.old /opt/pgs
   echo <version-anterior> > ~/.pgs
   systemctl start pgs
   ```

3. **Base de datos:** solo si la versión nueva migró la base y la anterior ya no arranca con ella (lo verás en `journalctl -u pgs`). Usa el backup más reciente que muestre `ls -t`:

   ```bash
   systemctl stop pgs
   ls -t /var/lib/pgs/backups/
   runuser -u pgs -- cp /var/lib/pgs/backups/pgs-AAAAMMDD-HHMMSS.sqlite3 /var/lib/pgs/pgs.sqlite3
   rm -f /var/lib/pgs/pgs.sqlite3-wal /var/lib/pgs/pgs.sqlite3-shm
   systemctl start pgs
   ```

4. **Contenedor entero:** con un snapshot de Proxmox hecho antes del update (desde el host). Se pierde lo subido después del snapshot:

   ```bash
   pct snapshot 120 antes_vX_Y_Z      # antes del update
   pct listsnapshot 120
   pct stop 120 && pct rollback 120 antes_vX_Y_Z && pct start 120
   pct delsnapshot 120 antes_vX_Y_Z   # cuando la versión nueva esté confirmada
   ```

   Si el almacenamiento no admite snapshots, usa `vzdump 120 --mode snapshot --storage local` (o `--mode stop`). En este LXC aparecen además snapshots `Update_AAAAMMDD_HHMMSS` que no crea ni el engine ni `pgs.sh`; vienen de alguna herramienta del host.

### Mensajes conocidos

- **`Update service unreachable — continuing with a normal update.`** Es un aviso, no un error. El helper del engine (`misc/update.sh`) consulta `community-scripts.org/api/update-info?slug=pgs` para saber si el script se retiró del proyecto oficial. Si no responde en 8 s, sigue con el update normal. Para `pgs` contesta `"state":"unknown"`, que también sigue con el update normal, así que no importa.
- **`✖️ in line 1209: exit code 1 ... CHOICE=$(whiptail ...)`** al pulsar Esc en el menú. Es un fallo del engine (`ui/menu.func`, función `start()`): con `set -e`, el código de salida de `whiptail` al pulsar Esc se trata como error en vez de como cancelación. No hace daño, porque el menú sale antes de tocar nada. Para cancelar sin ese mensaje, elige la opción 3.
- **Líneas `go: downloading ...`** en modo silencioso: son el compilador descargando dependencias. No es un error.
- **`No update script found for 'pgs' (file:///...)`**: `/usr/bin/update` apunta a una ruta que no existe dentro del LXC. Ver el arreglo de `file://` más arriba.

## DNS y Nginx Proxy Manager

1. **DNS interno (AdGuard → DNS rewrites):** `*.example.com` apunta a la IP de NPM. Los sitios son `<usuario>-<proyecto>.example.com`, así que el dominio raíz no hace falta.
2. **NPM → Proxy Host:**
   - **Domain names:** `*.example.com`. NPM da prioridad a los Proxy Hosts con nombre exacto (npm, adguard, etc.), así que los tuyos siguen funcionando; todo subdominio sin Proxy Host propio acaba en pgs.
   - **Destino:** `http` → `192.0.2.120` → `3000`.
   - **Cache Assets:** desactivado. pgs ya cachea, y la caché de NPM no se vacía con `ssh pgs cache`; además, su `include` puede interferir con la reescritura de `Host` de más abajo.
   - **SSL:** el certificado Let's Encrypt `*.example.com` (DNS Challenge) que ya tienes. Un certificado comodín no se puede emitir con HTTP-01. Activa Force SSL y HTTP/2.
3. pgs enruta por la cabecera `Host`, y NPM la pasa intacta. Sin más configuración, las URLs llevan el prefijo del usuario (`x-blog.example.com`). Para quitarlo, mira la sección siguiente.

La subida va por SSH directo a `192.0.2.120:2222`, no por el proxy HTTP. Si quieres que NPM siga siendo el único punto de entrada también para SSH, crea un **Stream** TCP en NPM (2222 → `192.0.2.120:2222`).

### URLs sin el prefijo de usuario

pgs resuelve cada host como `<usuario>-<proyecto>` y no tiene opción para quitar el prefijo (no hay modo de un solo usuario). Para publicar `blog.example.com` con un solo usuario, NPM reescribe la cabecera `Host` que envía a pgs:

- El visitante abre `blog.example.com`.
- NPM envía a pgs `Host: x-blog.example.com`.
- pgs sirve el proyecto `blog` del usuario `x`.

Los hosts que ya empiezan por `x-` pasan sin reescribir, así que `x-blog.example.com` sigue funcionando a la vez. Probado en NPM (OpenResty) con las dos formas de URL.

En el Proxy Host `*.example.com`: **Cache Assets desmarcado** y esto en la pestaña *Advanced* (Custom Nginx Configuration):

```nginx
location ~ ^/ {
    set $pgs_host $host;
    if ($host ~* ^(?!x-)([^.]+)\.example\.com$) { set $pgs_host "x-$1.example.com"; }

    proxy_pass http://192.0.2.120:3000;
    proxy_http_version 1.1;
    proxy_set_header Host               $pgs_host;
    proxy_set_header Upgrade            $http_upgrade;
    proxy_set_header Connection         $http_connection;
    proxy_set_header X-Forwarded-Scheme $scheme;
    proxy_set_header X-Forwarded-Proto  $scheme;
    proxy_set_header X-Forwarded-For    $remote_addr;
    proxy_set_header X-Real-IP          $remote_addr;

    add_header Strict-Transport-Security $hsts_header always;
}
```

Si el Proxy Host tiene una Access List (por ejemplo basic auth mientras pruebas), este `location` propio no hereda la autenticación del bloque de NPM: añade dentro `auth_basic "Authorization required";`, `auth_basic_user_file /data/access/<id>;` y `proxy_set_header Authorization "";`.

Por qué se hace así y no de otra forma:

- **No sirve una custom location `/`**: NPM pone su propio `proxy_set_header Host $host` justo después del texto avanzado, y pgs recibe dos cabeceras `Host` y responde 400. `$host` no se puede reasignar ni quitar la línea de NPM.
- **No sirve `location ^~ /`**: nginx lo trata como duplicado del `location /` que genera NPM (`duplicate location "/"`). Un `location` de expresión regular (`~ ^/`) no lo es, y gana al prefijo `/` de NPM.
- **Cache Assets tiene que estar desmarcado**: su `include` puede añadir `location` regex propios que se evalúan antes y se saltarían la reescritura (la página cargaría sin css/js).
- **Si NPM guarda con "Internal Error"**, la configuración no pasa `nginx -t`. Para ver el motivo, en la máquina de NPM: `cd /data/nginx/proxy_host && mv <id>.conf.err <id>.conf; nginx -t 2>&1 | grep -E 'emerg|failed'; mv <id>.conf <id>.conf.err`. Deja el `.err` como estaba al terminar.
- **Un fallo solo desactiva ese Proxy Host**: NPM comprueba cada host antes de aplicarlo y deja a los demás como estaban.

Para comprobar la parte de pgs sin tocar NPM, simula la cabecera:

```bash
curl -H 'Host: x-blog.example.com' http://192.0.2.120:3000
```

Si no montas la reescritura, configura `PGS_URL_FMT='https://x-%s.example.com'` (o `--url`) en `pgs-deploy` para que muestre la URL real.

## Cloudflare

Con `PGS_DOMAIN=example.com` los sitios cuelgan de un solo nivel (`<usuario>-<proyecto>.example.com`), así que el Universal SSL gratuito de Cloudflare los cubre. Con dos niveles (`*.pgs.example.com`) no, salvo con Advanced Certificate Manager.

- **SSL/TLS → modo Full (strict).** NPM ya presenta el certificado Let's Encrypt `*.example.com`. No uses Flexible: con Force SSL en NPM provoca bucles de redirección.
- **DNS:** un registro `*` proxied (nube naranja) hacia tu IP pública, o un Tunnel con el comodín `*.example.com` apuntando a `http://<IP de NPM>:80`. Los subdominios que ya tengan registro propio no cambian. El comodín también expone cualquier subdominio sin registro, que acabará en pgs con un 404.
- **SSH (2222) no pasa por Cloudflare.** El proxy solo cubre HTTP(S). Sube por LAN o VPN, o por un Tunnel con `cloudflared access` si necesitas subir desde fuera. Mantén el puerto 2222 sin publicar en el router.
- **Caché:** Cloudflare cachea los estáticos además de pgs (`PGS_CACHE_TTL`). Si tras un deploy no ves el cambio, purga la caché en Cloudflare.
- **IP real del cliente:** los logs de NPM verán IPs de Cloudflare salvo que uses `CF-Connecting-IP` (`real_ip_header` en la configuración avanzada de NPM). pgs no depende de ello.

## Usuarios

Los usuarios de pgs **no son usuarios de Linux**: son filas en la base SQLite (`app_users`, `public_keys`, `feature_flags`). En el LXC solo existe el usuario de sistema `pgs`, que ejecuta el servicio. pgs identifica a quien sube por su clave pública, no por el login SSH.

`pgs init` (upstream) solo funciona para el primer usuario y deja una cuota de 50 MB en total y 10 MB por fichero. En su lugar, usa el helper. Desde el host Proxmox, con la ruta completa (`pct exec` no tiene `/usr/local/bin` en el `PATH`):

```bash
pct exec 120 -- /usr/local/bin/pgs-user add x "ssh-ed25519 AAAA... tu@equipo"   # 10 GB total / 100 MB por fichero
pct exec 120 -- /usr/local/bin/pgs-user list
```

O desde dentro del contenedor (`pct enter 120`), donde basta `pgs-user`:

```bash
pgs-user add x "ssh-ed25519 AAAA... tu@equipo"
pgs-user addkey x "ssh-ed25519 AAAA... tu@portatil"
pgs-user limits x 20000 200                         # MB total, MB por fichero
pgs-user list
pgs-user del <usuario>                              # solo si no tiene proyectos
```

- **Nombres:** solo `a-z0-9`, porque el `-` separa usuario y proyecto en la URL. Aquí se usa `x`.
- **Una clave, un usuario:** una clave pública no puede pertenecer a dos usuarios.
- **Un usuario para todo:** todos los sitios cuelgan del mismo usuario (`x-blog`, `x-wiki`, ...), con una sola clave y una sola cuota. Un proyecto con el mismo nombre que el usuario (`/x`) se sirve sin prefijo en `x.example.com`.
- **Cuotas por defecto:** se cambian con `PGS_STORAGE_MAX_MB` y `PGS_FILE_MAX_MB`. Son por usuario; el límite total real lo marca el disco del LXC.
- **Renombrar:** no hay comando; habría que crear otro usuario y mover los proyectos. Elige bien el nombre.

## Uso desde tu equipo

pgs identifica al usuario por su clave pública SSH, no por el nombre de login: no hay contraseñas ni tokens. Los comandos de esta sección son para tu equipo (fish en CachyOS; también valen en bash salvo donde se indica).

### 1. Crear la clave

Si ya tienes `~/.ssh/id_ed25519`, sáltate este paso:

```fish
ssh-keygen -t ed25519 -C (whoami)@(hostname)
```

Acepta la ruta por defecto y pon una **passphrase**: protege la clave si alguien copia el fichero. Para no tener que escribirla en cada subida está el paso 4.

### 2. Darla de alta en pgs

Muestra la clave **pública** (la que acaba en `.pub`; la privada nunca sale de tu equipo):

```fish
cat ~/.ssh/id_ed25519.pub
```

Copia la línea entera (`ssh-ed25519 AAAA... usuario@equipo`) y, en el host Proxmox:

```bash
pct exec 120 -- /usr/local/bin/pgs-user add x "ssh-ed25519 AAAA... usuario@equipo"      # primera clave del usuario
pct exec 120 -- /usr/local/bin/pgs-user addkey x "ssh-ed25519 AAAA... usuario@portatil" # otro equipo, mismo usuario
```

### 3. Configurar el alias `pgs`

En `~/.ssh/config`:

```
Host pgs
  HostName 192.0.2.120
  Port 2222
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
  AddKeysToAgent yes
```

`IdentitiesOnly yes` hace que SSH ofrezca solo esa clave. Sin él, si el agente tiene varias cargadas, puede probar otra primero y pgs no reconocería al usuario.

Para probarlo:

```fish
ssh pgs stats
```

La primera vez SSH pregunta si confías en la clave de host del servidor: responde `yes`. Esa clave vive en `/var/lib/pgs/ssh_data` y no cambia con los updates. Si un día SSH avisa de que ha cambiado, es que se ha recreado el LXC o se ha perdido ese directorio.

### 4. Que no pida la passphrase en cada subida: `ssh-agent` y `ssh-add`

`ssh-agent` guarda la clave descifrada en memoria durante la sesión: escribes la passphrase una vez y `ssh`, `rsync` y `pgs-deploy` la usan sin preguntar.

**Arrancar el agente** (una sola vez). En CachyOS/Arch, `openssh` trae un agente como servicio de usuario de systemd:

```fish
systemctl --user enable --now ssh-agent.socket
set -Ux SSH_AUTH_SOCK $XDG_RUNTIME_DIR/ssh-agent.socket
```

`set -Ux` es de fish: guarda la variable para todas las terminales nuevas. En bash, añade `export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"` a `~/.bashrc`. Abre una terminal nueva y comprueba con `echo $SSH_AUTH_SOCK`.

**Cargar la clave:**

```fish
ssh-add ~/.ssh/id_ed25519       # pide la passphrase una vez
ssh-add -l                      # lista las claves cargadas
```

Con `AddKeysToAgent yes` en `~/.ssh/config` no hace falta ni el `ssh-add`: la primera conexión pide la passphrase y la carga sola en el agente.

| Comando | Para qué |
| --- | --- |
| `ssh-add -t 8h ~/.ssh/id_ed25519` | Cargarla solo durante 8 horas |
| `ssh-add -d ~/.ssh/id_ed25519` | Quitar esa clave del agente |
| `ssh-add -D` | Quitar todas |

- **Al reiniciar o cerrar sesión** el agente se vacía y la passphrase se vuelve a pedir una vez. Eso es lo esperado.
- **Error `Could not open a connection to your authentication agent`:** `SSH_AUTH_SOCK` no apunta a un agente en marcha. Repite los dos comandos de "Arrancar el agente" y abre una terminal nueva.
- **En KDE o GNOME** puede haber otro agente (de `gcr` o `gpg-agent`). Si `echo $SSH_AUTH_SOCK` ya muestra un socket y `ssh-add -l` responde, úsalo tal cual; no hace falta el de systemd.
- **Clave sin passphrase:** no pregunta nunca, ni tras reiniciar, pero cualquiera que copie el fichero puede publicar y borrar tus sitios. Resérvala para CI, con una clave propia dada de alta con `addkey` (ver "GitLab CI").

### 5. Subir y gestionar sitios

- **Comprobar la conexión:** `ssh pgs help` imprime la ayuda de pgs. Los ejemplos de esa ayuda mencionan `pgs.sh` y `erock-mysite.pgs.sh`: es texto fijo de upstream y no refleja tu dominio. `ssh pgs ls` en una instalación nueva responde `no projects found`. `ssh pgs stats` muestra la cuota usada.

```bash
rsync -rv --delete ./dist/ pgs:/misitio      # → https://x-misitio.example.com
rsync -rv --delete ./dist/ pgs:/x            # → https://x.example.com

ssh pgs help
ssh pgs ls
ssh pgs stats                                  # cuota y número de proyectos
ssh pgs rm misitio --write                   # sin --write solo simula
```

Un proyecto cuyo nombre empieza por `private` (por ejemplo `/private-notas`) solo es accesible por túnel o descargando los ficheros, no por la web pública.

En el sitio puedes añadir `_redirects` (`/* /index.html 200` para una SPA) y `_headers`. Formato: <https://pico.sh/pgs>.

### `pgs-deploy`: cliente estilo surge

`pgs-deploy` envuelve `rsync` y el alias SSH `pgs`. La autenticación es tu clave SSH (sin login ni token). No crea usuarios: eso se hace una vez con `pgs-user` en el servidor.

```bash
pgs-deploy ./dist blog                 # sube ./dist como proyecto "blog"
pgs-deploy -p blog ./dist              # igual, con opción
pgs-deploy                             # sube el directorio actual, con su nombre como proyecto
pgs-deploy ls                          # lista tus proyectos
pgs-deploy rm blog                     # borra el proyecto (pregunta antes)
```

| Opción | Efecto |
| --- | --- |
| `-p`, `--project <nombre>` | Nombre del proyecto (equivale al segundo argumento) |
| `-H`, `--host <alias>` | Alias SSH del servidor pgs (por defecto `pgs`) |
| `-u`, `--url <formato>` | Formato `printf` de la URL que imprime al terminar (por defecto `https://%s.example.com`) |
| `-h`, `--help` | Ayuda |

Para no repetir `--url` y `--host`, guárdalos en `~/.config/pgs-deploy.conf` (sintaxis shell):

```bash
PGS_SSH_HOST=pgs
PGS_URL_FMT='https://x-%s.example.com'
```

Precedencia: opciones > variables de entorno > fichero de configuración > valores por defecto. La URL por defecto asume la reescritura de `Host` en NPM; sin ella, usa `https://x-%s.example.com` como arriba.

Instalación: `mkdir -p ~/.local/bin && ln -s "$PWD/pgs-deploy" ~/.local/bin/` desde la carpeta del repo (con `~/.local/bin` en el `PATH`). Con un enlace, los cambios del repo se aplican sin reinstalar; `cp` también vale. Al terminar imprime la URL pública.

### Despliegue por commit con promoción y rollback

```bash
rsync -rv --delete ./dist/ pgs:/misitio-$(git rev-parse --short HEAD)
ssh pgs link misitio --to misitio-<sha> --write     # misitio ahora sirve esa versión
ssh pgs retain misitio- -n 5 --write                # conserva las 5 últimas misitio-* (la enlazada nunca se borra)
```

Para hacer rollback basta con volver a ejecutar `link` apuntando a un sha anterior.

### GitLab CI

Variables: `PGS_HOST` (IP o host del LXC) y `PGS_SSH_KEY` (tipo *File*, clave privada de un usuario dado de alta con `pgs-user`).

```yaml
deploy:
  stage: deploy
  image: alpine:3.20
  script:
    - apk add --no-cache rsync openssh-client
    - mkdir -p ~/.ssh && install -m 600 "$PGS_SSH_KEY" ~/.ssh/id_ed25519
    - ssh-keyscan -p 2222 "$PGS_HOST" >> ~/.ssh/known_hosts
    - rsync -rv --delete -e "ssh -p 2222" dist/ "$PGS_HOST:/misitio-$CI_COMMIT_SHORT_SHA"
    - ssh -p 2222 "$PGS_HOST" link misitio --to "misitio-$CI_COMMIT_SHORT_SHA" --write
```

## Notas

- **Dominios propios:** un dominio que no cuelga de `PGS_DOMAIN` también funciona. Necesita un registro TXT `_pgs.<dominio>` con valor `<usuario>-<proyecto>`, una entrada DNS hacia NPM y su propio Proxy Host en NPM apuntando a `:3000`.
- **Sin prefijo de usuario:** upstream no lo soporta (en `picosh/pico` solo hay tickets sobre dominios propios, #132, y sobre la caché de proyectos enlazados con `link`, #220). La reescritura de `Host` en NPM es la alternativa que no toca pgs (ver "URLs sin el prefijo de usuario").
- **Configuración:** tras editar `/etc/pgs/pgs.env`, ejecuta `systemctl restart pgs`.
- **Caché tras borrar un proyecto:** pgs guarda las respuestas hasta `PGS_CACHE_TTL` (600 s). Justo después de `pgs-deploy rm` la web puede seguir sirviendo la versión en caché un momento antes de dar `404 project not found`.

## Changelog

### 2026-12-18

- **`update`:** ya no aparecen los `curl: (22) The requested URL returned error: 404` del principio. El engine buscaba un rótulo ASCII propio para pgs, que no existe en su repo; `ct/pgs.sh` se salta esa búsqueda y se ve el mismo rótulo genérico que antes. Solo era estético: la actualización funcionaba.

### 2026-11-08

- **Datos personales fuera del repo:** dominio e IPs sustituidos por ejemplos (`example.com`, `192.0.2.x`). `pgs-deploy` trae `https://%s.example.com` por defecto (el dominio real va en `~/.config/pgs-deploy.conf`) y `pgs-install.sh` exige un dominio en lugar de usar uno fijo por defecto.
- **Versiones:** `pgs.sh` y `pgs-install.sh` siguen ahora la última *release* de GitHub (`releases/latest`) en lugar del tag `v20…` más reciente. Upstream publicó tags con fecha (`v2026.08.24.1`, `v2026.08.30.1`) entre `v4.0.4` y `v4.1.0` y luego volvió a semver; el script se quedaba en `v2026.08.30.1` sin ver `v4.1.x`. Primera actualización real: `v2026.08.30.1 → v4.1.2` (Go 1.27.3), verificada con subida, listado y borrado por `pgs-deploy` y con los sitios existentes.
- **`update`:** `/root/.pgs` solo se actualiza cuando la versión nueva ya responde. Antes, `fetch_and_deploy_gh_tag` la escribía nada más descargar, y un fallo posterior (Go, backup...) dejaba `update` diciendo `No update available` para siempre.
- **`update`:** si falla el backup de la base de datos, el servicio vuelve a arrancar. Antes se quedaba parado.
- **`update`:** la comprobación de arranque usa `PGS_WEB_PORT` de `/etc/pgs/pgs.env` en lugar de 3000 fijo.
- **`update`:** las cachés de Go se borran también cuando la compilación falla.
- **Repo:** publicado en GitHub ([asiercamara/pgs.sh-install](https://github.com/asiercamara/pgs.sh-install)) con la estructura del engine (`ct/pgs.sh`, `install/pgs-install.sh`), para instalar y actualizar desde la URL raw sin copiar ficheros. Instrucciones para pasar una instalación `file://` al repo.
- **README:** guía de la clave SSH (crearla, darla de alta con `pgs-user`, `~/.ssh/config` con `IdentitiesOnly`) y de `ssh-agent`/`ssh-add` para no repetir la passphrase.
- **README:** arreglo de `update` con instalaciones `file://` (antes decía, erróneamente, que bastaba con dejar la carpeta en el host). Nuevas secciones de actualización, rollback y mensajes conocidos.

### 2026-10-23

- Versión inicial: `ct/pgs.sh` (creación del LXC y `update` con compilación aparte, backup y rollback automático), `install/pgs-install.sh` (compilación, servicio systemd endurecido, `pgs-user` con cuotas) y el cliente `pgs-deploy`.
