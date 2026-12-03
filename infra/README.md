# Producción LinkVault (camino canónico)

Camino soportado en este change (`deploy-prod` / ADR-033): **Docker Compose + Traefik + Let's Encrypt** en un VPS.

**Alternativas de despliegue:** Fly, Railway, Render, k3s+Helm, Cloud Run y el VPS genérico sin este compose **no
están soportados**, y el repositorio no trae —ni debe traer— ningún manifiesto para ellos: la spec de
`platform/production-deploy` lo prohíbe como entregable, porque un manifiesto que nadie ejecuta es otra afirmación sin
comprobar. Lo único que este repositorio demuestra en cada corrida de CD es que `docker-compose.prod.yml` levanta y
responde.

## Piezas

| Artefacto | Rol |
|---|---|
| `docker/api.Dockerfile` | Imagen `api` (prompts en `/app/assets/ai/prompts`) |
| `docker/worker.Dockerfile` | Imagen `worker` |
| `docker/web.Dockerfile` | SPA Angular vía nginx |
| `docker-compose.prod.yml` | Stack completo: api, worker (≥1), web, mongo `rs0`, redis, almacén de objetos (`object-store`, SeaweedFS), Traefik |
| `infra/traefik/dynamic.yml` | Rutas `/p/`+`/api/`→api, else→web; CV rate/body; Referrer-Policy |
| `infra/traefik/access-log-no-query.md` | Logs sin query (`RequestURI` drop) |
| `object-store.js` (imagen de `api`) | `provision` y `verify` del almacén por la API S3 (ADR-052 §4): buckets, cifrado del de CV, sin reglas de caducidad |
| `infra/deploy/check-image-platforms.sh` | Comprueba en el registro que las imágenes existen para la plataforma del destino (ADR-052 §9) |
| [`infra/revision-despliegue.md`](revision-despliegue.md) | Procedimiento de revisión de toda la configuración de despliegue, con registro |
| `infra/ci/check-env-file.mjs` | Revisa un env file contra el contrato del compose sin imprimir valores |
| `infra/ci/check-verify-stages.mjs` | Mismas etapas y orden en los tres jobs `verify` (hasta la fila 35c) |

## Targets de deploy (placeholders)

Configura dos hosts distintos (o el mismo host con dos directorios/env files).

| Target | Trigger CD | Secrets (GitHub) | Compose env file (en el host) |
|---|---|---|---|
| **staging** | push/merge a `main` (verify verde) | `STAGING_HOST`, `STAGING_SSH_USER`, `STAGING_SSH_KEY`, `STAGING_SSH_HOST_KEY`, `GHCR_READ_USER`, `GHCR_READ_TOKEN` (los seis, desde `staging-host`; ver [«Destino de staging real»](#destino-de-staging-real)) | `.env.staging` en `/srv/linkvault-staging` |
| **prod** | tag `vX.Y.Z` semver | `PROD_HOST`, `PROD_SSH_USER`, `PROD_SSH_KEY`, `PROD_COMPOSE_DIR`; opcional `GHCR_READ_TOKEN` | `.env.prod` |

### Qué pasa según cuántos secrets haya (ADR-048 §3)

La regla anterior —«sin secrets el job de deploy falla»— dejaba el CD **rojo por construcción** en un repositorio sin
servidor, y detrás de ese rojo esperado se escondió un defecto real de build durante un mes. Hoy hay **tres**
resultados, y los decide un job `preflight` en cada workflow de CD:

| Secrets del target | Estado | Resultado del workflow |
|---|---|---|
| ninguno de los cuatro | `none` | **verde**, diciendo de forma visible que **no se desplegó** y por qué |
| los cuatro | `full` | se despliega y se comprueba con el smoke interno |
| algunos sí y otros no | `partial` | **fallo**, nombrando los que faltan: ahí alguien sí quería desplegar |

Un artefacto que no construye o no arranca es **fallo** en los tres casos, haya destino o no. Un dry-run sigue sin
contar como despliegue.

### Dónde van los secrets de producción, y por qué hay un entorno espejo

Los cuatro `PROD_*` pueden vivir como **secrets de repositorio** o como **secrets del environment `production`**. Las
dos opciones funcionan, pero la segunda tiene una trampa: el job que decide si hay destino **tiene que poder leerlos**.
Un preflight sin acceso a ese entorno los vería vacíos y reportaría «sin destino → verde» **para siempre**, aunque
estuvieran configurados — la misma mentira que este mecanismo corrige, mudada al peor sitio.

Por eso `cd-prod.yml` usa dos entornos:

- **`production-preflight`** — espejo **de solo lectura**, en el job `preflight`. **Sin reglas de protección, sin
  revisores y sin URL.** Si los `PROD_*` son secrets de repositorio, este entorno los hereda y no hay nada que hacer;
  si son secrets del entorno `production`, hay que **copiarlos también aquí**, o el preflight dirá que no hay destino.
- **`production`** — el entorno real, **solo** en el job de despliegue. Es el único sitio donde registrar un
  despliegue en producción es verdad, y donde una regla de protección con revisores hace lo que se espera de ella.

No se usa `production` en el preflight a propósito: cada job que referencia un entorno **registra un despliegue** en
él (producción aparecería como desplegada sin haberlo estado) y, si ese entorno exige revisores, el job se quedaría
**colgado** esperando aprobación, que no es ninguno de los tres resultados de arriba.

### Probar `cd-prod` sin tocar producción

`cd-prod` admite `workflow_dispatch` con `dry_run: true`: construye y **verifica** el artefacto y **no publica ni
despliega nada**. Importa porque el tag móvil de producción es `:latest`, que es además el **valor por defecto de
`IMAGE_TAG`** en `docker-compose.prod.yml`: una prueba que lo moviera dejaría a producción llevándose código de prueba
en el siguiente `docker compose pull`. En ese modo, el input `ref` dice **qué rama o commit construir**; vacío, la
referencia desde la que se lanza el dispatch. Sin él, el checkout usaría `tag` y la prueba correría el código anterior.

Imágenes en GHCR (nombres por defecto del compose):

- `ghcr.io/<owner>/linkvault-api:<tag>`
- `ghcr.io/<owner>/linkvault-worker:<tag>`
- `ghcr.io/<owner>/linkvault-web:<tag>`

Sustituye con `API_IMAGE` / `WORKER_IMAGE` / `WEB_IMAGE` + `IMAGE_TAG` en el env del host si hace falta.

## Destino de staging real

Esqueleto escrito **antes** de crear el host (tarea 5.1 de `staging-host`), para que la creación (tareas 5.2-5.10) y el
ensayo de reconstrucción (9.1-9.4) lo **sigan** y cada desviación se corrija aquí, en el texto. Las decisiones son de
[ADR-051](../docs/adr/ADR-051.md) y de los apartados D3, D4, D10, D11 y D14 del design de `staging-host`. Es un destino
del camino soportado (este compose con Traefik), no un camino distinto.

Los pasos de consola y de terminal **no se repiten aquí**: están en el runbook
[`docs/runbooks/oracle-cloud-a1.md`](../docs/runbooks/oracle-cloud-a1.md), y cada apartado enlaza el suyo y dice qué se
comprueba. **Pendiente (tarea X.Y)** marca un dato que solo da el host: se rellena con la salida de esa tarea, nunca con
un valor supuesto.

### Proveedor y región

Oracle Cloud Infrastructure, cuenta **Always Free** (ADR-051 §2; Fly.io se evaluó y se descartó por coste:
[ADR-054](../docs/adr/ADR-054.md)). Los recursos Always Free **solo existen en la región de origen**, que no se puede
cambiar; si no hay capacidad ARM, **no se cambia de región**: 45 minutos por sesión probando cada dominio de
disponibilidad, dos rondas, otro día en otra franja, y tras tres días el dato pasa al usuario (design D10). Runbook:
[§1 Crear la cuenta](../docs/runbooks/oracle-cloud-a1.md#1-crear-la-cuenta) y
[§6 «Out of host capacity»](../docs/runbooks/oracle-cloud-a1.md#6-si-sale-out-of-host-capacity).

- **Región de origen:** Pendiente (5.2).
- **Dominio de disponibilidad donde salió la instancia, y cada intento fallido (hora y dominio):** Pendiente (5.2).
- **Pago por uso o cuenta gratuita:** Pendiente (5.10), decisión del usuario
  ([runbook §11](../docs/runbooks/oracle-cloud-a1.md#11-decisión-pasar-a-pago-por-uso-tuya-tarea-510-de-35b)).

### Forma

`VM.Standard.A1.Flex`, **2 OCPU / 12 GB**, Ubuntu 24.04 `aarch64`: la plataforma `linux/arm64`, la misma que construye,
verifica y publica `cd-staging` (`TARGET_PLATFORM`). Volumen de arranque dentro del límite gratuito. La documentación de
Oracle aún dice 4 OCPU / 24 GB; la cifra que cuenta es la que muestra la consola de la cuenta (ADR-051 §Contexto).
Runbook: [§5 Crear la instancia](../docs/runbooks/oracle-cloud-a1.md#5-crear-la-instancia-ampere-a1).

- Comprobación (5.2), en el host: `uname -m` → `aarch64`, `nproc` → `2`, `free -g`.
- **Salidas reales y tamaño del volumen de arranque:** Pendiente (5.2).

### IP reservada

IP pública **reservada**, no efímera: el nombre (`<ip-con-guiones>.sslip.io`) y el certificado dependen de ella.
Runbook: [§8 IP pública reservada](../docs/runbooks/oracle-cloud-a1.md#8-ip-pública-reservada).

- Comprobación (5.2): `oci network public-ip get --public-ip-address <ip>` → `lifetime: RESERVED`. Reiniciar la
  instancia no lo prueba: una efímera también se conserva al reiniciar.
- **IP:** Pendiente (5.2).

### Cortafuegos en dos capas

Hay que abrir 80 y 443 en **las dos**, y nada más que 22, 80 y 443:

1. la **lista de seguridad de la VCN** (o su NSG), en la consola de Oracle;
2. las reglas **`iptables` propias de la imagen** Ubuntu de Oracle (`/etc/iptables/rules.v4`), que rechazan todo salvo
   22: abrir solo la VCN deja 80 y 443 cerrados **sin error visible**. Sin `ufw`, que choca con esas reglas.

Runbook: [§7 Abrir 80 y 443](../docs/runbooks/oracle-cloud-a1.md#7-abrir-80-y-443-dos-capas-oracle-y-ubuntu). La lista
de la VCN sobrevive a un reemplazo del volumen de arranque; las reglas `iptables`, no (se rehacen en 9.3).

- Comprobación (5.5), desde fuera y con un servidor temporal en 80 y 443: `nc -zvw3 <ip> 80` y `443` aceptan;
  `27017`, `6379` y `8080` fallan; tras reiniciar, lo mismo.
- **`sudo iptables -S INPUT`:** Pendiente (5.5).

### Redes de la pila y dirección de metadatos (design D18)

Cada proceso tiene sus redes, y `api` y `worker` no comparten ninguna: el worker no resuelve `api` ni llega a sus
métricas (ADR-056 §6).

| Red | Salida a Internet | Servicios |
|---|---|---|
| `edge` | sí | `traefik` (publica 80 y 443) |
| `internal` | no | `traefik`, `web` y `api` |
| `data-api` | no | `mongo`, `redis` y `api` |
| `data-worker` | no | `mongo`, `redis` y `worker` |
| `store-api` | no | `object-store` y `api` |
| `store-worker` | no | `object-store` y `worker` |
| `data-backup` | no | `mongo` y `backup-mongo` (solo durante un respaldo; ADR-066) |
| `store-backup` | no | `object-store`, `backup-objects` y `restore-objects` (solo durante un respaldo o una restauración; ADR-066) |
| `api-egress` | sí | `api` (correo, IA) |
| `worker-egress` | sí | `worker` (enriquecimiento, correo, push) |
| `backup-egress` | sí | `backup-push`, el único proceso del respaldo con salida y sin ninguna red de datos (compose del respaldo) |

- **La salida se comprueba en cada despliegue:** `infra/deploy/smoke.sh`, después del `/health`, abre desde `api` y
  desde `worker` una conexión TCP con 5 s de plazo a `smtp-relay.brevo.com:587` y a `openrouter.ai:443`, y falla
  nombrando el servicio y el destino (tarea 12.2). Antes de D18 la pila no tenía salida y nada lo detectaba.
- **Dirección de metadatos del proveedor (`169.254.169.254`):** ningún contenedor la necesita, así que una regla en la
  cadena `DOCKER-USER` descarta su tráfico hacia ella:

  ```bash
  sudo iptables -I DOCKER-USER -d 169.254.169.254/32 -j DROP
  ```

  Tiene que sobrevivir a un reinicio. **No** con `netfilter-persistent save` con Docker arriba, porque guardaría también
  las cadenas que Docker regenera. La forma exacta (por ejemplo, una unidad de systemd que la aplica después de
  `docker.service`) se fija y se anota en 12.7. No sobrevive al reemplazo del volumen de arranque: se rehace en 9.3. El
  host sí sigue llegando a la dirección (control positivo de 12.7).
- **Comprobación de la regla (12.7):** Pendiente.

### Docker

Docker Engine con los plugins de **Compose y Buildx** desde el **repositorio oficial de Docker** para `arm64`, no el
paquete `docker.io` de Ubuntu: `infra/deploy/check-image-platforms.sh`, que `deploy.sh` ejecuta en el host, usa
`docker buildx imagetools`. Runbook: [§10 Docker y usuario de despliegue](../docs/runbooks/oracle-cloud-a1.md#10-docker-y-usuario-de-despliegue).

- Comprobación (5.3): `docker version`, `docker compose version`, `docker buildx version` y
  `docker run --rm hello-world`.
- **Versiones instaladas** (son las mínimas comprobadas con este compose): Pendiente (5.3).

### Usuario de despliegue

Un usuario dedicado, **solo con clave**, shell `bash` y en el grupo `docker`. Estar en `docker` **equivale a root** en el
host (ADR-051 §4). SSH sin contraseñas ni `root` y con `AllowUsers` (`/etc/ssh/sshd_config.d/01-linkvault.conf`: el primer valor leído gana, así que va antes que el `50-cloud-init.conf` de la imagen). Runbook:
[§10](../docs/runbooks/oracle-cloud-a1.md#10-docker-y-usuario-de-despliegue).

- Secretos: `STAGING_SSH_USER` (el nombre) y `STAGING_SSH_KEY` (la clave **privada** `ed25519` de despliegue, sin frase
  de paso porque el CD la usa con `BatchMode=yes`). Es una clave **distinta** de la de administración del runbook §3;
  su parte pública va a `~/.ssh/authorized_keys` de ese usuario.
- Comprobación (5.4): `ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no <user>@<ip>` es rechazado,
  `sudo sshd -T` muestra `passwordauthentication no` y `ssh <user>@<ip> docker ps` funciona con la clave de despliegue.
- **Nombre del usuario y huella (`SHA256:…`) de la clave pública de despliegue:** Pendiente (5.4).

### Clave del host

`STAGING_SSH_HOST_KEY` es la clave **pública** `ed25519` del host, una línea `ssh-ed25519 <base64>` sin comentario.
Se obtiene **desde dentro, sin pasar por la red** que se quiere autenticar: del historial de consola de la instancia en
OCI (cloud-init la imprime entre `-----BEGIN SSH HOST KEY KEYS-----` y `-----END SSH HOST KEY KEYS-----`) o con
`cat /etc/ssh/ssh_host_ed25519_key.pub` desde la consola del proveedor; **nunca** con `ssh-keyscan` ni aceptando la
primera conexión. El CD la valida por lista blanca y la escribe en un `known_hosts` propio
(`infra/ci/prepare-staging-ssh.sh`), y cada `ssh` va con `StrictHostKeyChecking=yes` (design D3). Runbook:
[§9 Primer acceso](../docs/runbooks/oracle-cloud-a1.md#9-primer-acceso-y-puesta-a-punto-de-ubuntu).

- Comprobación (5.6): con un `known_hosts` temporal que solo contiene `<ip> <clave>`,
  `ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<tmp> <user>@<ip> true` sale 0, y con otra clave sale ≠0
  con `Host key verification failed`.
- Reconstruir el disco **cambia la clave**: hay que actualizar el secreto (9.3).
- **Huella (`SHA256:…`) de la clave del host:** Pendiente (5.6).

### Directorio fijo

`/srv/linkvault-staging`, propiedad del usuario de despliegue. **No es un secreto**: es la constante `STAGING_DIR` de
`cd-staging.yml`. Tiene que **existir antes** del primer despliegue: la copia crea `.incoming-<sha12>` con `mkdir` sin
`-p` y falla si falta el directorio fijo (design D4). Dentro viven la configuración instalada (la lista de
`infra/deploy/config-files.txt`), `.env.staging` y los cinco últimos `.incoming-<sha12>/`.

Toda orden manual de Compose se ejecuta **desde ese directorio** con
`docker compose -f docker-compose.prod.yml --env-file .env.staging …`, como `deploy.sh`. Una orden que **recree**
contenedores (`up`, `run`) lleva además `IMAGE_TAG=sha-<12 desplegado>`: sin él, el compose usa `:latest`, que es el
canal de producción.

- **Creado y con su propietario (`stat -c '%U %a'`):** Pendiente (5.7).

### `.env.staging`

Se crea a partir de `.env.example` siguiendo [«Variables de entorno (contrato prod)»](#variables-de-entorno-contrato-prod),
con permisos `600`, en el directorio fijo. **Nunca** está en el repositorio ni en el CD: el despliegue no lo toca
(`install-config.sh` no escribe nada fuera de su lista). Lo propio de staging (tarea 5.7):

- `PUBLIC_HOST=<ip-con-guiones>.sslip.io` y las URL base con ese nombre;
- `ACME_CA_SERVER` del entorno *staging* de Let's Encrypt para la primera emisión, y después el de producción (6.8-6.9);
- correo por Brevo (`MAIL_PROVIDER=smtp`, `MAIL_SMTP_HOST=smtp-relay.brevo.com`, `MAIL_SMTP_PORT=587`,
  `MAIL_SMTP_SECURE=false`), provisional y sin credenciales hasta 7.9;
- `AI_CHAIN=openrouter` y **sin** `AI_EMBED_CHAIN`: staging no tiene búsqueda (design D13);
- los secretos (`AUTH_JWT_SECRET`, `AI_VAULT_KEY`, `OBJECT_STORE_SSE_KEY`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`), generados
  con las órdenes de este README;
- las credenciales de datos (`REDIS_PASSWORD`, `MONGO_ROOT_USER` y `MONGO_ROOT_PASSWORD`), con `openssl rand -hex 32`:
  van sin codificar en `MONGO_URI` y `REDIS_URL`, y `check-env-file.mjs` exige el formato apto para URI (design D18);
- las del **respaldo** (ADR-066): `MONGO_BACKUP_USER` y `MONGO_BACKUP_PASSWORD` (mismo formato), `RESTIC_PASSWORD` (32 o más caracteres: `openssl rand -hex 32`; **sin copia no hay respaldo que
  valga**), las credenciales de los dos destinos (`BACKUP_OCI_*` y `BACKUP_OFFSITE_*`), `BACKUP_PING_URL` y los topes
  (`BACKUP_MAX_REPO_BYTES`, `BACKUP_OBJECTS_MAX_BYTES`, `BACKUP_REQUEUE_WINDOW_HOURS`). Se revisan con el compose del respaldo
  como **cuarto argumento** de `check-env-file.mjs`. Detalle en [`infra/backup/README.md`](backup/README.md).

Comprobación (5.7): `stat -c %a .env.staging` → `600` y
`docker compose -f docker-compose.prod.yml --env-file .env.staging config -q` sale 0.

**Copia fuera del host**, comprobada por suma SHA-256: contiene `AI_VAULT_KEY` (sin ella no se descifran las claves BYOK),
`OBJECT_STORE_SSE_KEY` (sin ella no se descifran los CV), `RESTIC_PASSWORD` (sin ella no se descifran las copias de seguridad) y `MONGO_ROOT_PASSWORD` (el usuario raíz vive en el
volumen de Mongo: con otra contraseña, la pila no entra a sus datos). Toda tarea que edita `.env.staging` actualiza la
copia.

- **Dónde está la copia:** Pendiente (5.8).

### Credencial del registro

`GHCR_READ_USER` y `GHCR_READ_TOKEN`: un token **clásico** solo con `read:packages` y **con caducidad**, porque las
imágenes de GHCR son privadas. Solo la usa `deploy.sh`, que la recibe por la entrada estándar: `docker login
--password-stdin` → descarga → `docker logout` (en un `trap`, también si falla), así que no queda en
`~/.docker/config.json` del usuario de despliegue (design D3).

- Comprobación (5.9): con el login, `docker pull ghcr.io/manuxd270516/linkvault-api:sha-<12>` funciona; tras
  `docker logout ghcr.io`, falla por autorización.
- **Caducidad del token** (también en el RUNBOOK): Pendiente (5.9).

### Nombre `sslip.io`

Sin dominio propio, el nombre público es `<ip-con-guiones>.sslip.io`, que `sslip.io` resuelve a esa IP; el certificado
es de Let's Encrypt por el reto HTTP-01 que Traefik ya hace, primero contra su entorno *staging* y después contra
producción (ver `ACME_CA_SERVER` arriba y design D11). Riesgos aceptados en ADR-051: `sslip.io` es un tercero gratuito
del que depende el DNS, los límites de emisión pueden compartirse con todos sus usuarios y la URL se publica sola en
Certificate Transparency al emitir el certificado.

- **Nombre:** Pendiente (5.7).
- **Resolución (`dig +short <nombre> @1.1.1.1` y `@8.8.8.8`) y si `sslip.io` figura en la Public Suffix List:**
  Pendiente (6.8).

### Qué vive solo en el host

Los datos de MongoDB y del almacén tienen **respaldo cifrado fuera del host**, en dos destinos (uno fuera de Oracle): una copia
nocturna, **RPO de 24 h**, retención de 7 diarias y 4 semanales y restauración ensayada en el host (ADR-066, que enmienda
ADR-051 §2). **No** tienen copia las colas de Redis (las repone el outbox al restaurar), los registros de acceso de Traefik
y la configuración de los últimos despliegues. Lo que se borra sigue en las copias hasta el plazo máximo de
[`infra/backup/README.md`](backup/README.md): **hasta 14 semanas**. Con el host se pierde también `.env.staging`, que tiene su
copia aparte, igual que `RESTIC_PASSWORD`.

| Qué | Dónde | Qué se pierde si se pierde el host |
|---|---|---|
| `.env.staging` | directorio fijo | nada, si la copia está al día: se restaura y se compara su suma |
| `REDIS_PASSWORD` y `MONGO_ROOT_PASSWORD` | `.env.staging` | con la copia, nada. Sin ella, Redis arranca con una nueva; Mongo no, porque su usuario raíz vive en `mongo-data` con la anterior, y sin ella esos datos solo se dejan atrás con `down -v` |
| `keyFile` de Mongo | `/tmp` del contenedor `mongo` | nada: se genera en cada arranque y no es un secreto (con un solo nodo no hace falta conservarlo) |
| datos de MongoDB | volumen `mongo-data` | hasta las últimas 24 h de cuentas, grupos, links, postulaciones y análisis (el respaldo nocturno los conserva) |
| almacén de objetos | volumen `object-store-data` | hasta las últimas 24 h de CV y snapshots (el respaldo nocturno los conserva) |
| colas de Redis | volumen `redis-data` | los trabajos en vuelo, sin copia: al restaurar, el reencolado del outbox repone los publicados poco antes del volcado |
| `RESTIC_PASSWORD` | `.env.staging` | con la copia, nada; sin ella las copias de seguridad no se pueden descifrar |
| certificados y cuenta ACME | volumen `traefik-letsencrypt` (`acme.json`) | nada que no se recupere: se emite de nuevo contra producción, y cuenta en sus límites |
| `access.log` de Traefik | volumen `traefik-logs` | el registro de accesos |
| configuración de los últimos despliegues | `.incoming-<sha12>/` (los cinco últimos) | la vuelta atrás sin GitHub, hasta el siguiente despliegue |

- **Lo que añadan los grupos 6-10 (lista de invitados del host, entre otros):** Pendiente (11.1).

### Reconstrucción por reemplazo del volumen de arranque

Si el host se pierde o se corrompe, se reconstruye con **«Replace boot volume»** de OCI con la imagen Ubuntu 24.04
`aarch64` (design D14): conserva la instancia, su forma, su IP reservada y su **capacidad** —no hay que volver a
conseguir una A1— y parte de un disco vacío. **No se fusiona nada a `main` mientras dure**: un push desplegaría contra un
host a medio reconstruir. Orden, cada paso en su apartado de arriba:

1. reemplazar el volumen de arranque y comprobar que es la misma instancia con la misma forma e IP;
2. [Docker](#docker) y [usuario de despliegue](#usuario-de-despliegue);
3. [cortafuegos](#cortafuegos-en-dos-capas) (solo `iptables`: la lista de la VCN sigue) y
   [clave del host](#clave-del-host), actualizando `STAGING_SSH_HOST_KEY`;
4. [directorio fijo](#directorio-fijo) y [`.env.staging`](#envstaging) restaurado desde su copia, comparando la suma;
   [credencial del registro](#credencial-del-registro);
5. relanzar **solo el job de despliegue** de la última corrida desplegada (GitHub lo deja hasta 30 días después de la
   corrida inicial) o, pasado ese plazo, las mismas dos órdenes del job desde la máquina del operador; el certificado
   se emite de nuevo contra producción;
6. reinstalar [la programación del respaldo](#respaldo-programado) (`linkvault-backup@<usuario>.timer`) y comprobar su siguiente
   disparo con `systemctl list-timers`; después, restaurar los datos con `infra/backup/restore.sh` (ver
   [`infra/backup/README.md`](backup/README.md) y `docs/RUNBOOK.md`).

Con pago por uso hay margen para crear la instancia nueva **antes** de terminar la vieja; es una variante que no se
ensaya.

- **Pasos que faltaban (defectos corregidos en este texto) y tiempo total del ensayo:** Pendiente (9.1-9.4).

### Respaldo programado

El respaldo nocturno (ADR-066) lo lanza un **timer de systemd del host** (`linkvault-backup@<usuario>.timer`, a las 06:30 UTC,
alrededor de las 03:30 en Argentina, con hasta 15 minutos de retraso aleatorio y `Persistent=true`: si el host estaba apagado,
la corrida perdida se hace al arrancar). La instancia es el nombre del **usuario de despliegue**. Las unidades llegan al host con
cada despliegue (están en `infra/deploy/config-files.txt`); instalarlas es una vez, con `sudo`, porque el usuario de despliegue
no lo tiene. Con el usuario de administración, y **siguiendo solo estos pasos** (cada paso que falte es un defecto de esta
documentación):

```bash
# 1) Copiar las dos unidades desde el directorio fijo (llegaron con el último despliegue).
sudo cp /srv/linkvault-staging/infra/backup/systemd/linkvault-backup@.service /etc/systemd/system/
sudo cp /srv/linkvault-staging/infra/backup/systemd/linkvault-backup@.timer /etc/systemd/system/
# 2) Que systemd las lea y activar el timer para el usuario de despliegue (sustituí <usuario> por su nombre).
sudo systemctl daemon-reload
sudo systemctl enable --now linkvault-backup@<usuario>.timer
# 3) Comprobar que quedó programado: la columna NEXT tiene que mostrar el siguiente disparo.
systemctl list-timers 'linkvault-backup@*'
```

El servicio ejecuta `/bin/bash /srv/linkvault-staging/infra/backup/run-backup.sh` como ese usuario, con `After=docker.service` y
`TimeoutStartSec=2h`. Un respaldo a mano: `bash /srv/linkvault-staging/infra/backup/run-backup.sh` (o
`sudo systemctl start linkvault-backup@<usuario>.service`). La unidad del timer lleva `Persistent=true`.

- **Franja sin despliegues: de 06:15 a 08:45 UTC.** `deploy.sh` no espera el candado del respaldo (es de 35b y no se toca): un
  despliegue dentro de la franja que recree `mongo` u `object-store` hace fallar **esa** corrida, con su aviso, y la noche
  siguiente respalda normal. `Persistent=true` puede disparar una corrida perdida fuera de la franja (al arrancar el host tras
  un apagado): el peor caso es el mismo, una corrida fallida con aviso.
- **Un solo candado:** `run-backup.sh`, `restore.sh` y `restore-drill.sh` toman `flock` sobre
  `/srv/linkvault-staging/.backup.lock`; el segundo sale sin tocar nada.
- **Swap:** el área de trabajo de los objetos es un `tmpfs` (memoria); un `tmpfs` puede ir a swap, así que `swapon --show` tiene
  que salir vacío o con swap cifrada (ADR-066, R8). Antes de desplegar este cambio, anotarlo aquí.
- **Compose ≥ 2.24** en el host (por `!reset` y `!override` del ensayo de restauración): `docker compose version`.

Qué se respalda, dónde, qué hacer con cada clase de falla y los tiempos medidos de restauración:
[`infra/backup/README.md`](backup/README.md). Restaurar y operar: `docs/RUNBOOK.md`, «Operar staging».

### Quién puede desplegar a staging
El guardia de `cd-staging` (solo una corrida de `main`, fuera del modo de prueba y con preflight `full`, despliega)
**evita accidentes**: un `dry_run` que despliega de verdad, una rama que pisa staging. **No autoriza**: no es un
control de acceso (ADR-051 §4). Quien tiene escritura en el repositorio puede escribir en una rama un workflow que lea
los secretos de staging y abra una sesión en el host, y el usuario de despliegue está en el grupo `docker`, que equivale
a root. Por tanto, **quien tiene escritura en el repositorio tiene root en staging**.

Quién tiene escritura, comprobado el 2026-10-08 (tarea 1.2 de `staging-host`; API de GitHub volcada a fichero y leída
con `node`, y la página de aplicaciones instaladas leída por el usuario):

1. **Colaboradores con escritura** (`permissions.push`): solo `manuXD270516`, el autor, con rol `admin`.
2. **Claves de despliegue con escritura** (`read_only: false`): ninguna; el repositorio no tiene claves de despliegue.
3. **GitHub Apps instaladas**: cinco, todas con acceso a **«All repositories»** (95 repositorios, `linkvault`
   incluido), con estos permisos concedidos:

   | Aplicación | Solo lectura | Lectura y escritura |
   |---|---|---|
   | Claude | commit statuses, metadata | actions, checks, code, discussions, issues, pull requests, repository hooks, workflows |
   | Cursor | administration, commit statuses, deployments, metadata, packages, pages | actions, checks, code, discussions, issues, merge queues, pull requests, workflows |
   | Railway App | metadata | actions, administration, checks, code, commit statuses, deployments, pull requests, workflows |
   | Render | Dependabot alerts, code, metadata | actions, checks, commit statuses, deployments, environments, issues, pull requests, repository hooks, workflows |
   | Vercel | metadata | administration, checks, code, commit statuses, deployments, issues, pull requests, repository hooks |

   Claude y Vercel tienen además una solicitud de ampliación de permisos **pendiente y no aprobada**; la tabla es lo
   concedido.

Ese día, además: ningún secreto de repositorio, de Dependabot ni de entorno, ninguna variable de Actions y un solo
entorno, `production-preflight` (sin secretos).

**Riesgo aceptado por el usuario el 2026-10-08.** Cuatro de las cinco aplicaciones (Claude, Cursor, Railway App y
Render) pueden escribir workflows, y Railway App y Vercel pueden escribir código y administración. Cualquiera de ellas
podría escribir en una rama un workflow que lea los secretos de staging, así que «quien tiene escritura = solo el
autor» (ADR-051 §4) **no se cumple al pie de la letra**: tiene escritura el autor y, a través de su instalación, cada una
de estas cinco aplicaciones. Se le ofrecieron tres salidas (restringir las aplicaciones a sus repositorios activos,
darles acceso a todos menos a `linkvault`, o desinstalar las que no usa) y eligió **aceptar el riesgo sin tocar la
configuración de las aplicaciones**. Staging tiene copias cifradas fuera del host, pero sus secretos dan root en el host y
`.env.staging` contiene `AI_VAULT_KEY`. Si cambian las aplicaciones o sus permisos, esta sección se rehace con la misma
comprobación.

## Prerrequisitos DNS / TLS

1. `PUBLIC_HOST` (p. ej. `app.example.com`) con A/AAAA al VPS.
2. Puertos 80 y 443 abiertos hacia Traefik (challenge HTTP de Let's Encrypt).
3. `ACME_EMAIL` válido para el registro ACME.

## Variables de entorno (contrato prod)

Copia `.env.example` → `.env.prod` (o `.env.staging`) y rellena. **Los dos procesos validan su configuración al
arrancar y terminan ≠0 *antes de escuchar* si algo falta**: la pila no arranca degradada, no arranca (ADR-048 §2).

Son **30 obligatorias por proceso** —29 del esquema zod más `AI_VAULT_KEY`, contadas una a una en
[`inventarios.md`](../openspec/changes/deploy-image-verification/inventarios.md) del change `deploy-image-verification`—,
pero casi todas las fija el propio `docker-compose.prod.yml` con un valor razonable o con uno literal que no depende
del operador (`NODE_ENV`, `MONGO_URI`, `REDIS_URL`, `S3_ENDPOINT`, `AI_PROMPTS_DIR`, `TRUST_PROXY`,
`OUTBOX_RELAY_ENABLED`…). **Lo que el env file tiene que aportar sí o sí son estas dieciséis**, declaradas como
`${VAR:?}`: sin ellas el `up` aborta nombrando la variable, antes de crear nada.

| Variable | Servicios que la exigen | Forma |
|---|---|---|
| `PUBLIC_HOST` | traefik | host público con A/AAAA al VPS |
| `ACME_EMAIL` | traefik | correo válido para el registro ACME |
| `PUBLIC_PAGE_BASE_URL` | api | URL absoluta **sin barra final** (`publicBaseUrl` la rechaza) |
| `WEB_BASE_URL` | api, worker | ídem; es la base de los enlaces que viajan en los correos |
| `AUTH_JWT_SECRET` | api | ≥32 caracteres y **distinto** del de `.env.example`: el esquema rechaza ese valor con `NODE_ENV=production` |
| `AI_CHAIN` | api, worker | en producción **no puede incluir `mock`** (ver abajo) |
| `AI_VAULT_KEY` | api, worker | **base64 de exactamente 32 bytes**; obligatoria aunque `AI_CHAIN=none` |
| `MAIL_PROVIDER` | api, worker | `smtp` \| `resend` \| `capture`; **sin valor por defecto a propósito** (ver «Correo») |
| `MAIL_FROM` | api, worker | remitente visible, p. ej. `LinkVault <noreply@tu-dominio>` |
| `S3_ACCESS_KEY` | api, worker, object-store | credencial del almacén de objetos |
| `S3_SECRET_KEY` | api, worker, object-store | ídem |
| `REDIS_PASSWORD` | redis, api, worker | **32-128 caracteres de `[A-Za-z0-9._~-]`** (`openssl rand -hex 32`): va sin codificar dentro de `REDIS_URL`, así que un `/`, `+`, `=`, `@` o `:` la rompe; `infra/ci/check-env-file.mjs` lo comprueba sin imprimir el valor (design D18 de `staging-host`) |
| `MONGO_ROOT_USER` | mongo, api, worker | 1-64 caracteres de `[A-Za-z0-9._~-]`: el usuario raíz de Mongo, sin codificar dentro de `MONGO_URI` |
| `MONGO_ROOT_PASSWORD` | mongo, api, worker | **32-128 caracteres de `[A-Za-z0-9._~-]`** (`openssl rand -hex 32`), por la misma razón que `REDIS_PASSWORD`. El usuario raíz solo se crea sobre un **volumen de Mongo vacío**: con uno anterior, la healthcheck falla y hay que partir de `down -v` |
| `OBJECT_STORE_SSE_KEY` | object-store | **64 hexadecimales en minúscula**: la clave del cifrado del bucket de CV (ver [«Almacén de objetos»](#almacén-de-objetos-cv-y-snapshots)) |
| `ENRICH_USER_AGENT` | worker | `User-Agent` identificable del extractor (obligación de la spec de extracción) |

Condicionales, que **no** salen en esa lista porque dependen del valor de otra variable, y que desde el change
`deploy-image-verification` valida el esquema de **los dos** procesos (antes solo el de `api`, así que un worker con
`MAIL_PROVIDER=smtp` y sin host arrancaba y fallaba al enviar el primer correo):

| Rama | Pasan a ser obligatorias |
|---|---|
| `MAIL_PROVIDER=smtp` | `MAIL_SMTP_HOST`, `MAIL_SMTP_PORT`; y `MAIL_SMTP_USER` con `MAIL_SMTP_PASSWORD`, juntas o ninguna (`MAIL_SMTP_SECURE` opcional) |
| `MAIL_PROVIDER=resend` | `RESEND_API_KEY` |
| `AI_CHAIN`/`AI_EMBED_CHAIN` con `openrouter` | `OPENROUTER_API_KEY`, y `OPENROUTER_MODEL` **terminado en `:free`** |
| `AI_CHAIN`/`AI_EMBED_CHAIN` con `mock` | `AI_MOCK_MODE` — **pero `mock` está prohibido en producción** |

Con valor por defecto en el compose, listadas porque son las que más se querrán cambiar: `S3_BUCKET` (`cvs`),
`S3_SNAPSHOTS_BUCKET` (`snapshots`), `AUTH_VERIFY_TOKEN_TTL_HOURS` (24) y `AUTH_RESET_TOKEN_TTL_SECONDS` (3600) — las
dos últimas son **obligatorias para el proceso** y el compose las cubre con el valor de producto.

**`mock` no es una opción en producción, y el fallo es un arranque abortado, no un aviso.** `parseAiConfig` lo prohíbe
en `AI_CHAIN` y en `AI_EMBED_CHAIN` cuando `NODE_ENV=production`, y `NODE_ENV=production` viene por **dos** caminos que
coinciden: horneado en `docker/api.Dockerfile` y `docker/worker.Dockerfile`, y vuelto a fijar con valor literal en el
`environment` del compose. Sin proveedor real, el valor que arranca es `AI_CHAIN=none`.

`AI_PROMPTS_DIR` no se toca: la imagen la hornea a `/app/assets/ai/prompts` y el compose la vuelve a fijar ahí.

**`ACME_CA_SERVER`** (opcional, traefik): el servidor ACME del que Traefik pide los certificados. Sin valor es el de
producción de Let's Encrypt (`https://acme-v02.api.letsencrypt.org/directory`). Para la primera emisión en un host
nuevo se usa su entorno de pruebas (`https://acme-staging-v02.api.letsencrypt.org/directory`), que no gasta el cupo de
producción; al pasar a producción hay que borrar `acme.json` entero, porque guarda la cuenta del servidor anterior.
Traefik ya **no monta** `/var/run/docker.sock`: solo usa el proveedor de fichero (`infra/traefik/dynamic.yml`).

### Correo: obligatorio, y el compose **no trae ningún servidor**

`MAIL_PROVIDER` va declarada como `${MAIL_PROVIDER:?}` **a propósito** (ADR-048 §2): el único valor que no exige nada
más es `capture`, y `CapturingMailer` **guarda los mensajes en memoria y no envía ninguno**. Un despliegue que arranca
y nunca entrega la verificación de una cuenta es peor que uno que se niega a arrancar, así que el `up` aborta
nombrando la variable en vez de elegir por ti. `capture` es de tests y CI; **no** de un despliegue.

Y `docker-compose.prod.yml` **no incluye ningún servicio de correo**: Mailpit solo existe en el `docker-compose.yml`
local. Hay que apuntar a algo de fuera. Dos caminos **sin cuenta de pago**:

- **`MAIL_PROVIDER=smtp` contra un servidor con usuario y contraseña, o contra un relay.** Desde `staging-host`
  (design D6) los dos adaptadores (`api` y `worker`) se autentican: `MAIL_SMTP_USER` y `MAIL_SMTP_PASSWORD`, **juntas o
  ninguna** (una sin la otra impide arrancar nombrando la que falta), y `MAIL_SMTP_SECURE` (`true` = TLS implícito,
  típico del 465; vacío o `false` = conexión en claro que, **con credenciales, exige STARTTLS** antes de autenticarse,
  típico del 587). Con credenciales el certificado del servidor **se verifica siempre**: un servidor sin cifrado o con
  un certificado que no se puede comprobar hace fallar el envío, sin mandar la contraseña. Sin credenciales se conserva
  el envío sin autenticación de siempre, que sirve para un relay que autorice por red o por IP (un MTA en el propio
  host, el de tu red o el de tu proveedor de VPS). Un rechazo del servidor se registra con su **clase** —credenciales
  rechazadas, cuota del proveedor agotada o sin clasificar— y el código SMTP, nunca con el usuario ni la contraseña.
  Staging usa Brevo así: `MAIL_SMTP_HOST=smtp-relay.brevo.com`, `MAIL_SMTP_PORT=587`, `MAIL_SMTP_SECURE=false`.
- **`MAIL_PROVIDER=resend` con una clave del nivel gratuito.** No pide tarjeta, pero sí una clave (`RESEND_API_KEY`) y,
  para enviar desde tu dominio, **verificarlo con SPF y DKIM**; mientras no lo verifiques, Resend solo deja enviar
  desde su dominio de pruebas y **solo a la dirección de tu propia cuenta**, lo que basta para probar el circuito
  entero con un usuario y no para dar de alta a nadie más. Los topes del nivel gratuito (mensual y diario) los publica
  Resend y cambian, así que **míralos en su página de precios** antes de contarlos como capacidad: aquí no se copian
  unos números que envejecerían solos. El DNS, paso a paso, en
  [RUNBOOK Paso 6 terdecies](../docs/RUNBOOK.md#paso-6-terdecies--correo-transaccional-verify--reset--adr-034).

**Qué pasa si no lo configuras bien**, medido contra el código y no supuesto:

- **El alta se completa igual.** `Register` (`apps/api/src/modules/auth/application/register.usecase.ts`) captura el
  fallo del envío, responde `201` con aviso, y el login **no** exige `emailVerified` (ADR-034 D3). Nadie se queda
  fuera por no tener correo.
- Lo que sí queda inutilizable: la **verificación de la cuenta** —el banner del SPA se queda para siempre y el reenvío
  tampoco llega—, la **recuperación de contraseña por autoservicio** (forgot → enlace → reset) y **las notificaciones
  por email**, que solo se envían a cuentas con `emailVerified = true` (`notifications/dispatch` y el digest semanal de
  grupo). El push no depende del correo.
- **Salida de operador para la contraseña:** el reseteo manual con Argon2id del
  [RUNBOOK Paso 6 duodecies](../docs/RUNBOOK.md#reseteo-manual-de-contraseña-operador). Para `emailVerified` **no hay
  procedimiento de operador escrito**, y decirlo es más útil que improvisar uno aquí: la cuenta queda usable pero sin
  verificar y sin correos de notificación.

`TRUST_PROXY=true` lo pone **solo** `docker-compose.prod.yml` (detrás de Traefik). No lo actives en el compose local ni en tests genéricos.

Cuando se active búsqueda (`FEATURE_SEARCH`): Meilisearch es **solo red interna** — no publicar su puerto en el
entrypoint público ni exponer `MEILI_MASTER_KEY`. En local el perfil `search` publica 7700 para `nx serve`; en prod
debe vivir en la red private/internal junto a api/worker (ver [RUNBOOK Paso 6 quattuordecies](../docs/RUNBOOK.md#paso-6-quattuordecies--meilisearch-perfil-search--adr-006-f2)).

## Arranque

En el host (con el repo o al menos compose + `infra/` + env):

```bash
docker compose -f docker-compose.prod.yml --env-file .env.prod config   # valida
docker compose -f docker-compose.prod.yml --env-file .env.prod pull
docker compose -f docker-compose.prod.yml --env-file .env.prod up -d --wait --wait-timeout 330
docker compose -f docker-compose.prod.yml --env-file .env.prod run --rm --no-deps api node object-store.js provision
docker compose -f docker-compose.prod.yml --env-file .env.prod run --rm --no-deps api node object-store.js verify
```

El `up` no crea los buckets: el healthcheck del almacén es de solo lectura. Los crea `provision`, por la API S3 y con la
imagen de `api` (idempotente: se puede repetir en cada despliegue), y `verify` comprueba sin escribir nada que el
almacén está como se entrega (ver [«Almacén de objetos»](#almacén-de-objetos-cv-y-snapshots)).

El plazo es el de la verificación del artefacto: la línea `WAIT_TIMEOUT` de `infra/ci/verify-artifact.sh`, con su
cálculo en el comentario (design D8 de `object-store`). Los dos workflows de CD aún llevan el literal anterior (360 s)
hasta que lean esa línea: `cd-staging` en 35b y `cd-prod` en 35c. Si el `up` falla, mira `docker compose ps` y
`docker compose logs api worker web` antes que nada: es lo que distingue «esta imagen no arranca» de «esta readiness
todavía no converge».

Escalar worker sin tocar el resto:

```bash
docker compose -f docker-compose.prod.yml --env-file .env.prod up -d --scale worker=2 --no-recreate
```

## Checklist pre-prod / relay único (OUTBOX)

- [ ] Exactamente **una** instancia de `api` con `OUTBOX_RELAY_ENABLED=true` (el servicio `api` del compose; no clones el servicio con relay en true).
- [ ] Si añades una segunda réplica de api, debe arrancar con `OUTBOX_RELAY_ENABLED=false` (hoy el compose no define una segunda; no uses `--scale api=2` con relay true).
- [ ] `TRUST_PROXY=true` solo en este compose.
- [ ] Consulta “un owner por grupo” (RUNBOOK Paso 6 quater) antes del primer deploy con datos migrados.
- [ ] Smoke de readiness **interno** (no Traefik público):

```bash
docker compose -f docker-compose.prod.yml --env-file .env.prod exec -T api \
  node -e "fetch('http://127.0.0.1:3000/health').then(async r=>{const t=await r.text();console.log(r.status,t);const j=JSON.parse(t);if(!r.ok||j.status!=='up')process.exit(1)}).catch(e=>{console.error(e);process.exit(1)})"
```

El cuerpo debe ser JSON Nest (`status`, `checks.mongo`, `checks.redis`), no HTML del SPA.

## Almacén de objetos (CV y snapshots)

El servicio `object-store` es **SeaweedFS**, elegido por una matriz ejecutada:
[`docs/object-store-matrix/matriz.md`](../docs/object-store-matrix/matriz.md) tiene cada celda con la orden que la
aprobó, y [ADR-052](../docs/adr/ADR-052.md), en «Elección», el producto y su versión, el **digest del índice** de la
imagen, la **fecha** en que se leyó y la tabla resumen. Sustituir el producto o subir su versión mayor **repite la
matriz** antes de cambiar la imagen por defecto (ADR-052, «Consecuencias»), con los scripts y los composes del mismo
directorio.

- Bucket de CV (`S3_BUCKET`, por defecto `cvs`): **cifrado por defecto** con la clave del almacén, privado, sin regla
  de caducidad; el objeto vive hasta que se borra el CV o la cuenta.
- Bucket de snapshots (`S3_SNAPSHOTS_BUCKET`): sin regla de caducidad en el almacén; los de más de 30 días los borra
  un barrido diario del `worker` (ADR-052 §7).

**La clave del cifrado de los CV es `OBJECT_STORE_SSE_KEY`**: 32 bytes en 64 hexadecimales en minúscula, que el almacén
lee de `WEED_S3_SSE_KEK`. Se genera con esta orden, la de ADR-052 «Elección»:

```bash
node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
```

Guarda `OBJECT_STORE_SSE_KEY` en el fichero de entorno del host y **cópiala fuera del host junto a `AI_VAULT_KEY`**, en
el mismo sitio y con el mismo cuidado: **perder la clave es perder los CV**, porque sin ella el almacén no puede
descifrarlos y no hay otra copia.

La clave es **obligatoria**: el almacén **no arranca** sin ella, ni con un formato distinto de **64** hexadecimales en
minúscula, ni sobre un volumen que arrancó alguna vez sin ella. En producción, Compose ni siquiera crea el contenedor
sin la variable (`${OBJECT_STORE_SSE_KEY:?}`); en los dos composes, un guardia de arranque sale con `64` (clave ausente
o mal formada) o `65` (el volumen tiene `.mini_sse_kek`, la clave que SeaweedFS genera cuando arranca sin ninguna).
Qué hacer en cada caso, y por qué nunca se borra ese fichero sin saber con qué clave se cifraron los objetos:
[RUNBOOK, «Operar los CV»](../docs/RUNBOOK.md#paso-6-octies--operar-los-cv).

**Qué queda sin autenticación, y quién lo alcanza (riesgo residual escrito; design D18 de `staging-host`, medida 2).**
`weed mini` arranca maestro, volumen, filer y pasarela S3 en un proceso y solo la pasarela (8333) pide claves.
El servicio lleva `-disableHttp`, así que **el filer (8888) ya no sirve objetos por HTTP** (desde `api` y desde `worker`,
`http://object-store:8888/` da 404 y la pasarela S3 sigue sirviendo con sus claves). Pero `mini` no tiene enlace por
componente y `-ip.bind=127.0.0.1` cierra también la pasarela (`provision` sale 1), así que **siguen escuchando, sin
autenticación**: el maestro (**9333**), el volumen (**9340**) y los gRPC (**18888**, **19333**, **19340** y **33646**;
medido además, **18333** y **23646**). **Los alcanzan `api` y `worker`**, cada uno por su red (`store-api` y
`store-worker`, ambas `internal: true` y sin puertos publicados), **y, mientras dura un respaldo o una restauración, el
lector de objetos del respaldo (`backup-objects`) y el cargador de la restauración (`restore-objects`)** por `store-backup`
(ADR-066, enmienda 3): sin salida a Internet, sin registros y con la imagen fijada por digest. `web`, Traefik, Mongo, Redis y
`backup-push` (el que envía los respaldos) ni siquiera resuelven `object-store`. Un proceso comprometido en `api`, en
`worker` o en uno de esos lectores puede, por tanto, hablar con esas interfaces; no se
filtra por destino (ADR-056 §5) y la firma JWT con `security.toml` queda fuera, porque sería un fichero con secreto
montado y la forma del servicio (ADR-052) no lo admite. La evidencia está en
[`matriz.md`](../docs/object-store-matrix/matriz.md), «Configuración con `-disableHttp` (35b D18)», y la decisión, en
[ADR-052](../docs/adr/ADR-052.md), «Consecuencias».

**`weed mini` guarda `-disableHttp` en el volumen** (`/data/mini.options`). Quitar la opción del compose no vuelve a
abrir el filer hasta el *segundo* arranque del almacén, y una prueba de que el filer responde sin ella tiene que partir
de un volumen nuevo. En staging no importa (parte de un volumen vacío con la opción puesta).

Comprobar el almacén, sin escribir nada (buckets, sin reglas de caducidad, cifrado del de CV, ningún snapshot de más de
31 días y acceso anónimo rechazado):

```bash
docker compose -f docker-compose.prod.yml --env-file .env.prod run --rm --no-deps api node object-store.js verify
```

## Levantar la pila entera en tu máquina (lo mismo que verifica el CI)

El CD demuestra en cada corrida que esta pila arranca, pero eso no servía de nada mientras el único modo de repetirlo
fuera leer el YAML de un workflow. Aquí está el procedimiento, y es **el mismo `up`** que ejecuta
`infra/ci/verify-artifact.sh`: mismo fichero de compose, misma selección de servicios y mismas banderas. Que no se
separen lo comprueba `tools/repo-checks` (`check-docs-stack-up`), que compara este bloque con el del script y falla
nombrando la diferencia.

**Lee esto antes de ejecutarlo, porque es la mitad que se suele omitir.** Al terminar tendrás **seis servicios sanos**
—`mongo`, `redis`, `object-store`, `api`, `worker` y `web`— y **ninguna URL que abrir**. En `docker-compose.prod.yml`
**Traefik es el único servicio que publica puertos** (80 y 443); los seis de abajo viven en redes `internal: true` (salvo
las dos de salida a Internet, una por proceso: `api-egress` y `worker-egress`) y no publican ninguno. `api` y `worker` no
comparten ninguna red (design D18 de `staging-host`). Este camino responde a «¿arranca el artefacto con su configuración real?», que
es justo lo que el CD verifica, y **no** a «¿puedo usar la aplicación?». Para desarrollar, usa el `docker compose up` +
`nx serve` del [README raíz](../README.md). Para un destino usable de verdad —con Traefik, DNS y TLS— hace falta un
host, y eso es la **fila 35** del plan (`staging-host`), que sigue abierta.

**Un volumen de Mongo anterior a D18** (sin usuario raíz) deja a `mongo` sin llegar a `healthy`
(`Authentication failed.`) y `up --wait` falla: el usuario raíz solo se crea sobre un volumen vacío. Se arregla con el
`down -v` del final y volviendo a levantar. Lo mismo con el almacén: `weed mini` guarda `-disableHttp` en el volumen,
así que para ver el filer sin esa opción hace falta un volumen nuevo.

<!-- repo-check: stack-up — este bloque se compara con infra/ci/verify-artifact.sh (tools/repo-checks/src/docs-stack-up.check.mjs). Si cambias uno, cambia el otro. -->

```bash
# 1) Las tres imágenes, con los mismos Dockerfile que publica el CD.
docker build -f docker/api.Dockerfile    -t linkvault-api:local    .
docker build -f docker/worker.Dockerfile -t linkvault-worker:local .
docker build -f docker/web.Dockerfile    -t linkvault-web:local    .

# 2) Un env file propio, partiendo de .env.example y con los secretos generados aquí mismo.
#    Las líneas añadidas al final GANAN: `--env-file` rellena un mapa y la última definición de cada clave es la
#    que queda. Por eso basta con anexar: .env.example trae `AI_CHAIN=mock`, que `parseAiConfig` PROHÍBE con el
#    NODE_ENV=production que las imágenes hornean, y este anexo lo deja en `none`.
#    `AUTH_JWT_SECRET` también hay que cambiarlo: el esquema rechaza en producción el valor de .env.example.
cp .env.example .env.local-stack
cat >> .env.local-stack <<EOF

# --- Lo que la configuración de producción exige y .env.example no trae ---
PUBLIC_HOST=localhost
ACME_EMAIL=ops@example.invalid
AI_CHAIN=none
AUTH_JWT_SECRET=$(node -e "process.stdout.write(require('crypto').randomBytes(48).toString('base64url'))")
AI_VAULT_KEY=$(node -e "process.stdout.write(require('crypto').randomBytes(32).toString('base64'))")
OBJECT_STORE_SSE_KEY=$(node -e "console.log(require('crypto').randomBytes(32).toString('hex'))")
REDIS_PASSWORD=$(node -e "console.log(require('crypto').randomBytes(32).toString('hex'))")
MONGO_ROOT_USER=linkvault
MONGO_ROOT_PASSWORD=$(node -e "console.log(require('crypto').randomBytes(32).toString('hex'))")
EOF

# 3) Qué imágenes usa el compose: las recién construidas, no las de GHCR.
export API_IMAGE=linkvault-api WORKER_IMAGE=linkvault-worker WEB_IMAGE=linkvault-web IMAGE_TAG=local

# 4) Valida la resolución antes de arrancar nada (aquí es donde salta una obligatoria que falte).
docker compose -f docker-compose.prod.yml --env-file .env.local-stack config >/dev/null

# 5) La pila, igual que en el corredor: sin traefik, con plazo y sin tirar del registro.
docker compose -f docker-compose.prod.yml --env-file .env.local-stack \
  up -d --wait --wait-timeout 330 --pull never mongo redis object-store api worker web

# 6) El almacén, por la API S3 y con la imagen de `api`: crear los buckets y el cifrado del de CV, comprobarlo (sin
#    escribir), y que el `worker` lee el bucket de CV con su propia configuración. Cada orden, con plazo.
timeout 180 docker compose -f docker-compose.prod.yml --env-file .env.local-stack run --rm --no-deps api node object-store.js provision
timeout 180 docker compose -f docker-compose.prod.yml --env-file .env.local-stack run --rm --no-deps api node object-store.js verify
timeout 180 docker compose -f docker-compose.prod.yml --env-file .env.local-stack run --rm --no-deps worker node s3-probe.js
```

Sobre las banderas, que no son decorativas:

- **`--pull never`** — si una imagen no está en tu daemon, el `up` tiene que **decirlo**, no descargar de GHCR una
  versión anterior y arrancarla como si fuera la que acabas de construir.
- **`--wait --wait-timeout 330`** — el plazo sale de los `start_period` y las ventanas de reintento de este mismo
  compose, encadenadas (`object-store` 60 s + 6×10 s = 120 s y, solo entonces, `api`/`worker` 60 s + 12×10 s = 180 s
  → 300 s de suelo, × 1,10 y redondeado hacia arriba a múltiplo de 30). El número, su cálculo y los tiempos medidos
  viven en un solo sitio, `infra/ci/verify-artifact.sh`.
- **la selección de servicios** — `traefik` queda fuera a propósito: exige DNS y un certificado ACME reales.

Qué mirar cuando termine. Como no hay puertos publicados, se entra con `exec`; el cuerpo tiene que ser el JSON de
readiness de Nest, no un `200` cualquiera ni el HTML del SPA:

```bash
dc() { docker compose -f docker-compose.prod.yml --env-file .env.local-stack "$@"; }

dc ps --format 'table {{.Service}}\t{{.Status}}'
dc exec -T api    node -e "fetch('http://127.0.0.1:3000/health').then(async r=>console.log(r.status, await r.text()))"
dc exec -T worker node -e "fetch('http://127.0.0.1:3001/health').then(async r=>console.log(r.status, await r.text()))"

# Preguntar desde dentro no prueba que otro contenedor llegue: una imagen que solo escucha en loopback da 200 arriba y
# el borde recibe `ECONNREFUSED`. `api` y `worker` no comparten red, así que cada una se pide desde un contenedor de la
# suya: `api` desde `web` (solo en `internal`, como ve la pila Traefik) y `worker` desde `object-store` (que está en
# `store-worker` y trae `curl`). Las dos tienen que dar `HTTP/1.1 200 OK`; es la misma comprobación que hace
# `infra/ci/verify-artifact.sh` (tarea 7.10 de `object-store`; design D18, tarea 12.1).
dc exec -T web wget -S -q -O /dev/null -T 10 http://api:3000/health
dc exec -T object-store curl -sS -D - -o /dev/null --max-time 10 http://worker:3001/health

# `web` no se comprueba con un 200: un nginx sirviendo otra cosa también responde 200. Se exige la raíz de la
# aplicación Angular en el cuerpo, igual que hace el healthcheck del compose y la verificación del artefacto.
body="$(dc exec -T web wget -qO- http://127.0.0.1/)"
case "$body" in
  *'<lv-root'*) echo 'ok: web sirve el documento del SPA' ;;
  *) echo 'FALLA: web responde, pero el cuerpo no es el documento del SPA' ; exit 1 ;;
esac
```

Lo que se vio al repetirlo con el almacén nuevo (2026-09-27, Docker 29.8.0; las imágenes, construidas con otro nombre
y exportadas en el paso 3; `provision: ok`, `verify: ok` y `s3-probe: ok` en el paso 6):

```text
SERVICE        STATUS
api            Up 12 seconds (healthy)
mongo          Up 18 seconds (healthy)
object-store   Up 19 seconds (healthy)
redis          Up 18 seconds (healthy)
web            Up 18 seconds (healthy)
worker         Up 12 seconds (healthy)
200 {"status":"up","service":"api","version":"0.0.0","checks":{"mongo":{"status":"up"},"redis":{"status":"up"}}}
200 {"status":"up","service":"worker","version":"0.0.0","checks":{"mongo":{"status":"up"},"redis":{"status":"up"}}}
ok: web sirve el documento del SPA
```

Y al terminar, **con `-v`**: sin borrar los volúmenes, el siguiente arranque parte de una mongo ya inicializada y de un
almacén con los buckets ya creados, que es justo lo que esconde los fallos de arranque que esto busca.

```bash
docker compose -f docker-compose.prod.yml --env-file .env.local-stack down -v --remove-orphans
```

## CD (GitHub Actions)

- `.github/workflows/cd-staging.yml` — `main` → verify → **construir (load, sin push) → verificar el artefacto →
  publicar lo verificado** en GHCR → ssh compose pull+up staging → smoke interno.
- `.github/workflows/cd-prod.yml` — tag `vX.Y.Z` → verify **de todo el workspace** → **construir (load, sin push) →
  verificar el artefacto → publicar lo verificado** en GHCR → ssh compose pull+up prod → smoke interno. Misma
  estructura y mismos scripts que `cd-staging`.

**Qué pasa si no hay secrets** está arriba, en «Qué pasa según cuántos secrets haya (ADR-048 §3)»: son **tres**
resultados y los decide un job `preflight`, no la presencia de los secrets en un `if:`. La regla anterior —«sin
secrets el job de deploy falla»— queda **revocada** por ADR-048 §3; lo que se mantiene de ADR-033 D10 es que un
dry-run **no** cuenta como despliegue y que el pipeline nunca afirma haber desplegado. Un artefacto que no construye o
no arranca es **fallo** en los tres casos, y un destino **a medias** también.

**El verify de un release corre sobre todo el workspace, no sobre `nx affected`.** Un tag apunta casi siempre a un
commit que ya está en `main`: base y cabeza coinciden, el conjunto afectado sale **vacío** y `nx affected` termina con
`No tasks were run` y **código 0**. Sería un «verify verde» sin haber ejecutado nada, justo antes de desplegar a
producción. `cd-prod` usa `nx run-many --all` y, además, `infra/ci/assert-release-projects.sh` falla si el conjunto de
proyectos de algún target del release sale vacío (`run-many --all` tampoco garantiza que se ejecute algo). Ese guardia
es **solo** del release: en `ci.yml` y `cd-staging.yml` el conjunto vacío es legítimo —un merge que solo toca
documentación no afecta a ningún proyecto— y allí pondría en rojo merges sanos.

**El tag de release se valida con una expresión anclada** (`infra/ci/assert-semver-tag.sh`): `v1.2.3` y `v0.1.0` pasan;
`v1.2.3abc`, `v1.2`, `v01.2.3`, `1.2.3` y los prerelease tipo `v1.2.3-rc.1` se rechazan nombrando el tag. Los ceros a
la izquierda se rechazan porque `v01.2.3` y `v1.2.3` se leen igual y son **dos tags distintos** para git y para el
registro.

### Construir → verificar → publicar, en un solo job (ADR-048 §4)

Las tres imágenes se construyen con `load: true` y **sin `push`**, se levanta con ellas la pila de
`docker-compose.prod.yml` en el propio corredor (`infra/ci/verify-artifact.sh`) y **solo entonces** se publican
(`infra/ci/publish-artifact.sh`). Los tres pasos viven en el **mismo job** porque tienen que ocurrir en el **mismo
daemon**: una imagen cargada vive solo ahí, así que publicar desde otro sitio la reconstruiría y subiría bits que
nadie ha arrancado.

Qué levanta exactamente esa verificación, y qué deja fuera:

- **el mismo `docker-compose.prod.yml` que se despliega**, nunca un compose escrito para CI — el defecto de ADR-048 §2
  (variables que los procesos exigen y el compose no daba) vivía **literalmente** en ese fichero, así que verificar
  otro no habría encontrado nada;
- `mongo`, `redis` y `object-store` como dependencias, y `api`, `worker` y `web` como lo que se verifica; **mongo queda
  como replica set de un nodo** (`rs0`, primario escribible), igual que en producción, porque con instancia suelta una
  transacción multi-documento fallaría **solo** en el despliegue real;
- **sin Traefik y sin certificados** (exigen DNS y ACME, fuera de alcance) y **sin publicar ni un puerto**: las redes
  son `internal: true` (salvo `api-egress` y `worker-egress`, las de salida a Internet) y ningún servicio de aplicación
  publica nada, así que la readiness se comprueba desde dentro con `docker compose exec`. Abrir puertos para poder mirar cambiaría la configuración que se está verificando;
- el env file es `infra/ci/verify.env`, **versionado y de relleno**, con `AI_CHAIN=none` porque `mock` está prohibido
  con el `NODE_ENV=production` que las imágenes hornean. Ese fichero **no sirve para desplegar** y lo dice en su
  cabecera.

El `/health` de `api` y de `worker` declara indicadores de mongo y redis, y **ninguno mira el almacén de objetos**.
Por eso, después del `up`, la verificación aprovisiona y comprueba el almacén con la imagen de `api`
(`object-store.js provision` y `verify`) y comprueba que el `worker` lee el bucket de CV con su propia configuración
(`s3-probe.js`). Y antes de descargar nada comprueba que cada imagen existe para la plataforma del destino
(`TARGET_PLATFORM`, `linux/arm64` en `cd-staging`): las propias en el daemon y las de terceros en su registro, con
`infra/deploy/check-image-platforms.sh`; si falta, el fallo es del artefacto, no del registro.

Por eso la publicación es `docker push` del tag ya cargado y **nunca** una segunda construcción (`push: true` o
`buildx build --push`), y por eso el script comprueba en la propia corrida la **identidad por digest** entre lo
publicado y lo verificado —digest de repositorio de la imagen local contra el `Digest:` que devuelve
`docker buildx imagetools inspect`— y falla si difieren.

Tags que publica cada workflow:

| Workflow | Tag | Cuándo |
|---|---|---|
| `cd-staging` | `sha-<12>` (inmutable) | en toda corrida que publique |
| `cd-staging` | `:staging` (móvil) | **solo** desde `main`: una corrida de rama no mueve el canal |
| `cd-prod` | `vX.Y.Z` (inmutable) | en toda corrida de release que publique |
| `cd-prod` | `:latest` (móvil) | en toda corrida de release que publique; **nunca** en modo prueba |

`:latest` no es cosmético: es el **valor por defecto de `IMAGE_TAG`** en `docker-compose.prod.yml`, así que moverlo
decide qué se lleva el siguiente `pull` de un host que no ha desplegado nada.

**Modo de prueba:** `workflow_dispatch` con `dry_run: true` construye y verifica **sin publicar nada** (útil para
probar el workflow desde una rama sin dejar imágenes en el registro). En `cd-prod` va acompañado del input `ref`
(ver arriba).

Los tres scripts se ejecutan igual en local que en CI, que es la razón de que sean scripts y no pasos inline. Contra
un registro local (`docker run -d -p 5000:5000 --name lv-registry registry:2`):

```bash
export API_IMAGE=127.0.0.1:5000/linkvault-api WORKER_IMAGE=127.0.0.1:5000/linkvault-worker \
       WEB_IMAGE=127.0.0.1:5000/linkvault-web IMAGE_TAG=sha-000000000001
infra/ci/verify-artifact.sh && infra/ci/publish-artifact.sh   # MOVING_TAG=staging para mover el canal
infra/ci/teardown-artifact.sh
```

Operaciones de operador (password reset, GC de huérfanos, ack BullMQ): ver `docs/RUNBOOK.md` Paso 6 duodecies.

## Minutos de la suite end-to-end

Medición de la tarea 7.8a de `e2e-suite` (ADR-053 §1.2), separada de la de `arm64` de `object-store` (ADR-052
«Elección»). El repositorio es privado en el plan Free: **2000 minutos de Actions al mes**, compartidos con los demás
repositorios privados de la cuenta (el 2026-10-01 consumieron 19 de ellos otros dos repositorios).

Cómo se mide: `…/runs/<id>/timing` devuelve `billable` y `total_ms` a 0 también en corridas facturadas, así que los
minutos salen de los jobs de la corrida (`gh api repos/{owner}/{repo}/actions/runs/<id>/jobs`), redondeando cada job
hacia arriba al minuto, y se cruzan con la facturación por día (`gh api users/<usuario>/settings/billing/usage?year=…`).

| Corrida (2026-10-01) | Qué hizo | Jobs | Minutos |
|---|---|---|---|
| 36827569812 | `local` con `--rehearse-remote`; cayó en el paso 7 (lectura del cuerpo del sondeo) | `e2e-stack (local)` 332 s | **6** |
| 36827566128 | `target: staging` fuera de `main`: rojo por el guardia, cero pruebas | `staging solo desde main` 4 s | **1** |
| 36828990658 | `local` con `--rehearse-remote`, en verde | `e2e-stack (local)` 289 s | **5** |

Una corrida completa con el ensayo remoto cuesta **5-6 minutos** (`ubuntu-24.04`, sin `arm64`); la del guardia, 1.

**Umbral (ADR-053 §1.2): 70 % de los 2000 minutos = 1400.** Antes de lanzar `e2e.yml` se lee el consumo del mes
(`gh api users/<usuario>/settings/billing/usage/summary`, todas las SKU `actions_linux*`); con 1400 o más, no se lanza
y la suite se ejecuta en local con el mismo comando (`pnpm nx run web-e2e:e2e-stack`), sin minutos.

**Disparador (Q2, decisión del usuario del 2026-10-02): `e2e.yml` se queda solo a demanda** (`workflow_dispatch`), ni en
cada pull request ni cada noche. Tomada con estas cifras y con el consumo de la cuenta ese día: 337 minutos del mes, 37
de ellos de este repositorio; la cuota se comparte con los demás repositorios privados, que gastaban unos 240 al día.
Cambiar de disparador es otra decisión del usuario, con una medición nueva.
