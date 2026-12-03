## Context

35b (`openspec/changes/staging-host/`) decidió el host de staging (design D10, D14, D18; ADR-051 §2) y lo dejó escrito
en `infra/README.md` («Destino de staging real») y en el runbook `docs/runbooks/oracle-cloud-a1.md`. Lo que falta es
**crearlo**: tareas 5.2-5.6 y 12.7 de 35b, después el ensayo de reconstrucción 9.1-9.3. Al 2026-12-03 el servidor no
existe (`RUNBOOK-DESPLIEGUE.md`, «Dónde estamos»: «VM de Oracle — Falta, Vos») y el código que va antes de los
secretos ya está en `main` (PR-1 #86, PR-1b, #92, #93).

Lo que hoy se hace a mano, y qué parte es automatizable:

| Paso (runbook de Oracle / tarea de 35b) | Hoy | Con este change |
|---|---|---|
| §1-2 cuenta, MFA, región de origen | consola | igual (owner) |
| §2.4 compartimento | consola | Terraform |
| §3 claves SSH de administración | `ssh-keygen` | igual; la pública entra por variable |
| — clave de despliegue (35b 5.4) | la generaba 35b | tarea 3.1 (`ssh-keygen`, fuera del repositorio) |
| — clave de API de OCI | no existía | **una por sesión**, creada y borrada en la consola con MFA (D2) |
| §4 VCN, subred, IGW, lista de seguridad (5.5, capa 1) | asistente de la consola | Terraform |
| §5 instancia A1 2/12 (5.2) | formulario de la consola | Terraform, forma fija en el código |
| §6 «Out of host capacity» | reintentos a mano | igual de a mano: un `apply` = un intento (D7) |
| §7 `iptables` 80/443 (5.5, capa 2) | SSH, en orden | cloud-init + `host-setup.sh` (D4) |
| §8 IP reservada, quitando la efímera | dos ediciones de la VNIC | Terraform, sin efímera (D1) |
| §9 clave del host (5.6) | historial de consola a mano | historial copiado de la consola web + `host-key.sh --from-file` (D5) |
| §9 actualizar, `unattended-upgrades`, UTC | SSH | `host-setup.sh` |
| §10 Docker oficial, `deploy`, `sshd` (5.3, 5.4) | SSH | `host-setup.sh` |
| fase 2.3 `fail2ban` (C3) | SSH | `host-setup.sh` |
| 12.7 regla `DOCKER-USER` persistente | sin forma fijada | unidad + temporizador systemd (D4) |
| §11 pago por uso, estimador, presupuesto, cuotas (5.10, fase 1) | consola | estimador y paso a pago por uso: consola; cuotas y presupuesto: Terraform, **al tomar la decisión de 5.10** (D1, Q2) |
| 9.1-9.3 reconstrucción | consola + SSH | «Replace boot volume» en consola + `host-setup.sh` (D8) |

Restricciones que manda el contexto:

- **Reglas de corte de costo** (`RUNBOOK-DESPLIEGUE.md`): nada fuera de Always Free; la instancia **exactamente**
  2 OCPU / 12 GB aunque la cuenta ofrezca más (regla 2); el estimador en 0 antes de pagar por uso (regla 3).
- **Repositorio público:** ni IP, ni OCID, ni nombre del tenancy, ni región elegida, ni claves en ficheros
  versionados (regla de corte 9).
- **No martillear la API de Oracle** (runbook §6.3): sin scripts de reintento automático.
- **La regla 12.7 no se guarda con `netfilter-persistent save` con Docker arriba** (`infra/README.md`).
- **La clave del host se obtiene sin fiarse de la red** (35b D3, 5.6): nunca `ssh-keyscan` ni aceptar la primera
  conexión.
- **`main` está congelado entre PR-1b y PR-2 de 35b**, salvo ventanas del owner (Q1).
- **Ningún agente ni CI toca la nube.** Todo `apply` lo lanza el owner, con el `plan` revisado.
- **El owner tiene poco tiempo y este change no debe retrasar el host** (debate ronda 1, PO-1 y PO-2): si Terraform no
  da un host en dos sesiones con problemas propios (código, herramienta o cuenta), se vuelve al runbook manual sin
  rehacer nada; la falta de capacidad no consume ese plazo (Q6).

## Goals / Non-Goals

**Goals:** que crear el host sea `tf.sh apply` + `host-key.sh` + `/lv:staging-check --phase host`; que reconstruirlo
no pierda la instancia ni la IP; que la regla de corte 2 la hagan cumplir el código, sus tests y un comprobador del
plan, no la atención del owner; que la persistencia de 12.7 quede fijada; que el estado y las credenciales no puedan
llegar al repositorio; que nada reintente solo contra la API de Oracle; que **lo mínimo para crear el host vaya
primero** (tramo 1) y el resto después, con el host ya creado (tramo 2).

**Non-Goals:** crear la cuenta, el MFA, el paso a pago por uso o el estimador (consola, owner); secretos de la
aplicación o del CD, `.env.staging` y su copia, la credencial del registro, el despliegue y el certificado (35b 5.7-5.9
y grupo 6); el respaldo (`staging-backups`); producción; desplegar con Terraform; un backend remoto de estado; el job
de CI de Terraform (diferido a 35c, Q3); **desbloquear Brevo o el pago por uso, o automatizar la búsqueda de
capacidad A1**, que siguen siendo del owner y manuales; cambiar ninguna decisión de ADR-051.

## Decisions

### D1. Alcance: el host y su red primero; cuotas y presupuesto con la decisión de pago por uso

**Recursos gestionados**, y **solo estos tipos** (lista cerrada que comprueba `plan-check.mjs` sobre el plan real, D9):

| Recurso (`oracle/oci`) | Fichero | Cuándo | Por qué es gratis |
|---|---|---|---|
| `oci_identity_compartment` | `network.tf` | primer `apply` | los compartimentos no se facturan |
| `oci_core_vcn`, `oci_core_internet_gateway`, `oci_core_route_table`, `oci_core_subnet` | `network.tf` | primer `apply` | Always Free (VCN) |
| `oci_core_security_list` (TCP 22/80/443, ICMP tipo 3) y `oci_core_default_security_list` vacía | `network.tf` | primer `apply` | parte de la VCN |
| `oci_core_instance` | `compute.tf` | primer `apply` | Always Free (A1) con la forma de abajo |
| `oci_core_public_ip` (`RESERVED`) | `compute.tf` | primer `apply` | regla de corte 3: el estimador la confirma en 0 antes de pagar por uso |
| `oci_limits_quota` | `governance.tf` | con `governance_enabled = true`, al tomar la decisión de 35b 5.10 (sea sí o no) | política, sin coste |
| `oci_budget_budget`, `oci_budget_alert_rule` (real y pronóstico al 100 %) | `governance.tf` | además con `payg_budget_enabled = true`, solo si la decisión es pasar a pago por uso | sin coste |

Las fuentes de datos (`data`) no se limitan: solo leen.

**La forma es un literal, no una variable.** `shape = "VM.Standard.A1.Flex"`, `shape_config { ocpus = 2,
memory_in_gbs = 12 }` escritos tal cual en `compute.tf`. Un literal solo cambia con un commit que el guardia del
repositorio rechaza (D9). Si la regla 2 cambiara, cambia el guardia en el mismo commit, a la vista.

**Volumen de arranque:** `boot_volume_size_in_gbs` por variable con validación 50-100, `boot_volume_vpus_per_gb = 10`
literal (uno mayor se factura con pago por uso), `preserve_boot_volume = false` e
`is_preserve_boot_volume_enabled = false` **literales**, con test (debate R3): un volumen huérfano tras terminar la
instancia o tras reemplazar el disco ocuparía cupo gratuito sin que nadie lo vea. Tras cada intento fallido por
capacidad, el owner revisa en la consola (*Block Storage → Boot Volumes*) que no quedó ningún volumen huérfano.

**IP sin efímera.** La VNIC se crea con `assign_public_ip = false` y la IP reservada se asocia a su IP privada
(`private_ip_id`). Desaparece el baile del runbook §8.

**Región de origen.** `precondition` en la instancia: `var.region` es la región de origen del tenancy (leída con
`data.oci_identity_tenancy` + `data.oci_identity_regions`). Una región distinta falla en el `plan` (debate R4): los
recursos Always Free solo existen en la región de origen.

**Dominio de fallo** opcional (`fault_domain`, por defecto sin fijar) para probar otro dentro del mismo dominio de
disponibilidad (debate R13).

**Cuotas y presupuesto, con la decisión de 5.10 (debate PO-9, Q2).** El primer `apply` crea solo el host y su red,
para no añadir pasos a la sesión que más importa. `governance_enabled` se enciende cuando el owner toma la decisión de
pago por uso (35b 5.10), y `payg_budget_enabled` además si la decisión es sí; ese `apply` va en el mismo momento de
convertir la cuenta, como exige el runbook. La instancia declara `depends_on = [oci_limits_quota.staging]`, sin efecto
mientras la cuota no exista (`count = 0`). Las tres cuotas (`standard-a1-core-count`, `standard-a1-memory-count`,
`total-storage-gb`) son **por dominio de disponibilidad** (supuesto S6, comprobado): sin `where request.ad = …` se
aplicarían a cada dominio. Por eso las sentencias fijan 2 OCPU, 12 GB y 200 GB `where request.ad = '<dominio elegido>'`
y ponen cero en el resto (`where request.ad != …`).

- *Descartado:* cuotas en el primer `apply`. Más superficie en la sesión crítica, y en la cuenta gratuita un error de
  forma ya falla al crear.
- *Descartado:* NSG en vez de lista de seguridad; dos raíces de Terraform con estados separados (un operador, un
  host; `prevent_destroy` y `plan-check.mjs` cubren lo que importa).

### D2. Proveedor, versión y autenticación por sesión

- `required_providers { oci = { source = "oracle/oci", version = "9.15.0" } }`, **exacto**, un solo bloque `provider`
  sin `alias`. `required_version` exacto (la última 1.x estable el día de la tarea 1.1), escrito también en
  `.terraform-version`, que lee `tf.sh`.
- `.terraform.lock.hcl` **versionado**, con hashes para `windows_amd64`, `linux_amd64` y `linux_arm64`.
- **Reintentos del proveedor apagados:** `disable_auto_retries = true`. El proveedor reintenta por defecto durante
  minutos los `429`, los `500` y los errores de red (supuesto S1, comprobado). «Out of host capacity» llega como `500`,
  pero la 9.15.0 ya no lo reintenta aunque los reintentos estén encendidos; la opción sigue porque cubre los demás
  `500` y `429`. Sin `retries_config_file`, que tendría prioridad sobre ella.
- **Autenticación: una clave de API por sesión** (debate PO-3, R6). Antes de cada sesión de `plan`/`apply`, el owner
  crea una clave de API en la consola (*My profile → API keys*; entrar a la consola exige MFA), la deja en
  `~/.oci/` con su perfil y, **al terminar la sesión, la borra en la consola** y borra el fichero. La tarea que cierra
  cada sesión lo verifica (en la consola no queda ninguna clave de API activa), y **antes de pasar a pago por uso es
  obligatorio que no quede ninguna**. Así la clave, que equivale a administrar el tenancy y no pide MFA, vive horas y
  no meses.
- **Excepción durante el protocolo de capacidad** (debate PO-14): mientras dure el protocolo de 35b 5.2 y **solo con
  la cuenta gratuita**, la clave puede vivir entre sesiones, como mucho 3 días. Se borra obligatoriamente al crearse el
  host, al agotarse el protocolo o antes de pasar a pago por uso, lo que pase primero.
- **Opción:** `auth = "SecurityToken"` con `oci session authenticate` (token de sesión de una hora obtenido por el
  navegador con MFA), para quien ya tenga la CLI `oci` instalada (supuesto S7). No es el camino por defecto porque
  **exige instalar la CLI `oci`**, que el camino por defecto no necesita (PO-5, PO-14).
- **La CLI `oci` es opcional** (PO-5). Nada del camino por defecto la necesita: la clave del host sale del historial
  copiado desde la consola web (D5) y la comprobación de credenciales es un `plan` que lee los dominios de
  disponibilidad.
- **Los agentes no leen `~/.oci/**`**: lo dice el README de Terraform. El change no toca ninguna configuración de
  permisos; el README sugiere **al owner** sumar por su cuenta una regla de denegación de lectura de `~/.oci/**` en
  la configuración de permisos de Claude Code (debate N11, Q8).

### D3. La imagen se fija a propósito

La imagen de Ubuntu 24.04 `aarch64` es la variable `image_ocid` en `terraform.tfvars` (no versionado: el OCID dice la
región). `outputs.tf` expone como información la última imagen compatible (`data.oci_core_images`). Tomar «la última»
directamente haría que cada imagen nueva propusiera reemplazar el disco; `plan-check.mjs` lo rechazaría igual (D9).

### D4. Primer arranque: cloud-init entrega un único script idempotente, sin plantillas

**Entrega (debate R8).** `cloud-init.yaml.tftpl` se renderiza con `templatefile` **solo** para los valores públicos;
el script **no** pasa por `templatefile`:

- `write_files` con `encoding: b64` y `content = filebase64("host-setup.sh")` →
  `/usr/local/sbin/linkvault-host-setup.sh` (0755). Así ni `${…}` de bash ni `%{…}` pueden interpretarse como plantilla.
- `write_files` → `/etc/linkvault/host-setup.env` (0644) con `DEPLOY_SSH_PUBLIC_KEY=…` y `ADMIN_USER=ubuntu`: solo
  claves **públicas**. La variable de Terraform valida `^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$` (sin comentario), y el
  script lee el fichero **línea a línea**, aceptando solo esas dos claves y el mismo formato, **sin `source`** (debate
  N8): un valor malformado no se ejecuta como shell.
- `runcmd`: ejecutar el script. Nada más.
- Tamaño: el `metadata` completo de la instancia, con `user_data` ya en base64 y las claves públicas, queda por debajo
  del límite de Oracle de **32 000 bytes** para `metadata` y `extendedMetadata` juntos (supuesto S9, comprobado); el
  guardia y el test lo miden así (D9).

**El script** (`infra/staging/terraform/host-setup.sh`) tiene `set -Eeuo pipefail` (la `E` hace que el `trap … ERR` se herede en funciones y subshells; debate C4), una
variable `STEP` que `main` actualiza **antes** de cada paso, una función `main` que llama a los
pasos en orden, una línea de registro por paso y, para `apt`, `-o DPkg::Lock::Timeout=600` (debate R10: en el primer
arranque `unattended-upgrades` puede tener el candado). Cada paso comprueba antes de cambiar, así que se puede volver
a ejecutar en un host vivo. Además:

- **Se instala a sí mismo** (debate N1): si `$0` no es `/usr/local/sbin/linkvault-host-setup.sh` (por ejemplo, la
  copia por `scp` de D8), `main` empieza copiándose ahí con `install -m 0755`, para que P10 compare siempre el script
  que corrió por última vez.
- **Marca de fallo** (debate N7, C4): `trap … ERR` escribe `LINKVAULT-HOST-SETUP-FAILED step=$STEP` en `/dev/console`
  antes de salir; así el historial de consola dice qué paso falló, y `host-key.sh` se niega si la ve.

**Orden**, vigilado por el guardia dentro del bloque `main`:

1. UTC.
2. `apt-get update` y `full-upgrade` no interactivos.
3. **`iptables` INPUT 80/443** (debate R9 y R12):
   - el script **falla** si INPUT no tiene un `REJECT` (la imagen no es la esperada, supuesto S10);
   - si faltan, inserta `ACCEPT` de TCP 80 y 443 con estado `NEW` justo antes del primer `REJECT` (posición calculada);
   - **`netfilter-persistent save` solo si `iptables-save` no muestra cadenas ajenas a la imagen** (`DOCKER*`,
     `f2b-*`) (debate N9; antes decía «si `dockerd` no está instalado», que no cubre un `fail2ban` ya arrancado);
   - **si las hay** (reejecución en un host vivo), no hay `save`: edita
     `/etc/iptables/rules.v4` de forma idempotente (añade las dos líneas antes del `REJECT` de `INPUT` si faltan),
     valida el resultado con `iptables-restore --test` y aplica en vivo con `iptables -I`;
   - nunca `netfilter-persistent reload` ni `restart`: vaciarían en vivo las cadenas de Docker.
4. Docker Engine, CLI, `containerd.io`, Buildx y Compose desde `download.docker.com` (`signed-by`); nunca `docker.io`.
5. `fail2ban` con la jaula `sshd`.
6. `unattended-upgrades` activado por `/etc/apt/apt.conf.d/20auto-upgrades`.
7. Usuario `deploy`: sin contraseña, `/bin/bash`, grupo `docker`, `authorized_keys` desde `host-setup.env`.
8. `/etc/ssh/sshd_config.d/01-linkvault.conf` (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`,
   `PermitRootLogin no`, `AllowUsers ubuntu deploy`); el `01-` va antes que el `50-cloud-init.conf` de la imagen
   porque en `sshd` gana el primer valor leído. `sshd -t` y, solo si pasa, `systemctl restart ssh`.
9. `/srv/linkvault-staging` de `deploy`.
10. **Regla 12.7** (debate R11):
    - **dos unidades** (debate N5), con el mismo `ExecStart` idempotente (comprueba con `iptables -C DOCKER-USER -d
      169.254.169.254/32 -j DROP`, inserta con `-I` solo si falta, falla si la cadena no existe):
      - `linkvault-metadata-guard.service`: `Type=oneshot`, `RemainAfterExit=yes`, `After=docker.service
        netfilter-persistent.service`, `Requires=`/`PartOf=`/`WantedBy=docker.service`: corre cada vez que arranca
        Docker y queda `active`;
      - `linkvault-metadata-guard-recheck.service`: `Type=oneshot` sin `RemainAfterExit`, `Requisite=docker.service`
        (no arranca Docker si está parado), disparada por `linkvault-metadata-guard.timer` cada 5 minutos, por si algo
        vació la cadena sin reiniciar Docker (supuesto S11). Un `oneshot` con `RemainAfterExit=yes` no se volvería a
        ejecutar desde el temporizador: por eso son dos;
    - nunca `netfilter-persistent save`.
11. **Marca de fin:** solo si todo lo anterior terminó bien, el script escribe `LINKVAULT-HOST-SETUP-OK sha256=<sha
    del propio script>` en `/dev/console` (debate R10). Un fallo en cualquier paso escribe en su lugar la marca de
    fallo (N7) y termina el script; cloud-init lo registra como error.

**Sin reinicio automático**: el owner copia la clave del host del historial antes de reiniciar (D5).
**Sin secretos en `user_data`**: lo leen los procesos del host en `169.254.169.254` y queda en el estado; los
contenedores no llegan por 12.7.

- *Descartado:* todo en directivas de cloud-init (el módulo `packages` instalaría `fail2ban` antes del `save`, y no se
  podría reejecutar); el script por `templatefile` (choque de sintaxis, R8); reglas de `DOCKER-USER` en `rules.v4`;
  descargar el script de GitHub en el arranque; Ansible.

### D5. La clave del host, por el proveedor y sin CLI obligatoria

**Camino por defecto (PO-5):** el owner abre en la consola web *Instancia → More actions → Console history → Capture*,
copia el texto a un fichero fuera del repositorio y ejecuta `infra/staging/host-key.sh --from-file <fichero>`. El
script:

1. exige `LINKVAULT-HOST-SETUP-OK` (sin ella: cloud-init no terminó o falló; sale ≠0 y pide mirar el historial, **sin
   reintentar**);
2. falla si el historial muestra `LINKVAULT-HOST-SETUP-FAILED` o un error de cloud-init (`fails_with_setup_error`),
   citando el paso, aunque más arriba haya una marca de éxito de una ejecución anterior;
3. extrae la única línea `ssh-ed25519 …` entre `-----BEGIN SSH HOST KEY KEYS-----` y `-----END SSH HOST KEY KEYS-----`;
   cero o más de una → sale ≠0;
4. imprime la clave sin comentario y su huella `SHA256:`.

**Opcional, con la CLI:** `host-key.sh --instance <ocid>` hace la captura con `oci compute console-history` y borra la
captura al terminar.

La clave es el valor de `STAGING_SSH_HOST_KEY` (35b 6.1) y su huella va a `infra/README.md`. El canal es la consola de
Oracle sobre TLS con sesión con MFA, no el puerto 22 que se quiere autenticar.

- *Descartado:* `oci_core_console_history` en Terraform (captura antes de que cloud-init termine); inyectar la clave
  privada del host (quedaría en metadatos y estado); `ssh-keyscan`.

### D6. Estado y credenciales fuera del repositorio, y `tf.sh` que lo exige

- **Backend local con ruta fuera del repositorio**: `backend "local" {}` y `init -backend-config="path=…"`.
- **`infra/staging/terraform/tf.sh`** (debate R7) es la única forma documentada de ejecutar Terraform aquí:
  - `tf.sh check`: `fmt -check -recursive`, `init -backend=false -lockfile=readonly`, `validate` y `test` (sin
    credenciales; es lo que sustituye al job de CI mientras este se difiere, Q3);
  - `tf.sh plan` y `tf.sh apply`: **se niegan** si la ruta del estado no está configurada o cae **dentro de cualquier
    work tree de git** (no solo de este repositorio: también el checkout principal y otros worktrees), o si la versión
    de `terraform` no es la de `.terraform-version`. La ruta se normaliza antes de comparar (`cygpath -m` en Git
    Bash), así que `C:\…`, `C:/…` y `/c/…` dan lo mismo (debate N6);
  - `tf.sh plan` **ejecuta `check` antes** y se niega si falla (debate PO-17); siempre con `-out`, y pasa el plan
    por `plan-check.mjs`;
  - `tf.sh plan --refresh-only`: para sincronizar el estado tras una reconstrucción por consola (D8); también pasa
    por `plan-check.mjs`;
  - `tf.sh apply` solo aplica un plan guardado que haya pasado `plan-check.mjs` (D9), con las mismas opciones con
    que se planificó (`--rebuild`, `--allow-delete`);
  - no reintenta nada.
- **Qué contiene el estado:** OCID, IP reservada, región, `user_data` renderizado (claves públicas y el script) y,
  con pago por uso, el correo de las alertas. Sin claves privadas. No da acceso, pero el repositorio público no debe
  llevarlo.
- **Copia:** tras cada sesión, `staging.tfstate` **y `terraform.tfvars`** (debate R2) se copian al mismo sitio que la
  copia de `.env.staging` (35b 5.8), comparando sumas con `node`.
- **`.gitignore`**: `**/.terraform/`, `*.tfstate`, `*.tfstate.*`, `*.tfvars` con `!*.tfvars.example`, `*.tfplan`,
  `tfplan`, `crash*.log`, `*.local.tf`, `override.tf`, `*_override.tf`. `.terraform.lock.hcl` sí se versiona.
- **`terraform.tfvars.example`** con marcadores `<…>`; el guardia rechaza en él algo con forma de OCID o de IPv4.
- **Si algo sale raro** (debate PO-11), en el README antes que nada: **no** ejecutar `destroy`; mirar la consola; si
  no está claro qué pasó, volver al runbook manual (Q6) y avisar. Los procedimientos de recuperación (`import` tras
  perder el estado, `state rm` de una instancia `tainted`, importar un host creado a mano) van a un **anexo** del
  README, no al camino normal.
- **Rotación de la clave de `deploy`** (debate N8), en el README: nueva clave fuera del repositorio, su pública en
  `terraform.tfvars` y en `/etc/linkvault/host-setup.env`, reejecutar el script, actualizar `STAGING_SSH_KEY` y la
  huella, y quitar la vieja de `authorized_keys`.

### D7. «Out of host capacity»: un `apply` es un intento

- El dominio de disponibilidad es `availability_domain_number` (1-3); el dominio de fallo, opcional (D1).
- Con `disable_auto_retries = true`, un `apply` sin capacidad falla una vez y termina. La red y el compartimento
  quedan creados y el siguiente intento los reutiliza.
- **Protocolo de 35b 5.2, sin cambios:** 45 minutos por sesión, cada dominio, dos rondas, anotando cada intento (hora,
  dominio, línea de error sin OCID) en una nota **acumulada**; otro día, otra franja; tras tres días, al owner con la
  decisión de 5.10 (regla de corte 1). Prohibido envolver `apply` en un bucle, un `watch`, una tarea programada o un
  «cazador» de capacidad.
- **Distinguir errores** (debate R13, en el README): `Out of host capacity` (500) es falta de capacidad y se sigue el
  protocolo; `LimitExceeded` o `QuotaExceeded` (400) es un límite o una cuota de la cuenta: **no** se reintenta, se
  mira *Limits, Quotas and Usage*; un `409` con nombre repetido es otro problema (supuesto S8: un compartimento o una
  VCN creados antes con el mismo nombre) y se resuelve con Q5, no recreando.
- **Instancia `tainted`** tras un intento: procedimiento en el anexo (D6), supuesto S4.

### D8. Reconstrucción: «Replace boot volume» por consola, el script rehace el host

**Camino principal (debate PO-10): el de 35b D14.** En la consola, *Instancia → Replace boot volume*, con la imagen
Ubuntu 24.04 `aarch64` y la opción **«Preserve the boot volume»** desmarcada (debate R3). Después, en este orden
(debate N2, corregido por C2): `tf.sh plan --refresh-only` y `tf.sh apply` de ese plan, para que el estado vea el
disco nuevo; **luego** se copian a `terraform.tfvars` el `source_id` y el tamaño del volumen **que quedaron en el
estado**, leídos con `node` de `terraform show -json` (no los que se recuerdan de la consola); y al final un
`tf.sh plan` normal que tiene que salir **sin cambios** (supuesto S12). **Nunca `--rebuild` después de una reconstrucción por
consola**: con `terraform.tfvars` desalineado, propondría reemplazar otra vez el disco recién hecho.

**Siempre al final (debate R1):** el disco nuevo vuelve a ejecutar el `user_data` de la instancia, que puede ser más
viejo que el `host-setup.sh` de la rama. Por eso **toda** reconstrucción termina copiando el `host-setup.sh` actual con
`scp` (con `StrictHostKeyChecking=yes` y `UserKnownHostsFile=<tmp>` con la clave nueva ya fijada, debate R15) y
ejecutándolo con `sudo bash` (el script se instala a sí mismo, N1), y la fila P10 comprueba que el script instalado
en el host es el del árbol de trabajo (o el sha dado con `--setup-sha`).

**Camino opcional, por Terraform, probado una vez:** cambiar `image_ocid` a una imagen más nueva y `tf.sh plan
--rebuild`. Si el plan muestra `oci_core_instance.staging` con `source_details` como «update in-place» (supuesto S2),
`tf.sh apply` lo aplica; si dice «must be replaced», `prevent_destroy` lo detiene y se usa la consola.
`plan-check.mjs` rechaza cualquier cambio en `source_details` **sin** `--rebuild`.

- `prevent_destroy = true` en la instancia y la IP: un plan que destruya o reemplace cualquiera de las dos falla.
- **Lo que cambia siempre:** la clave del host → `host-key.sh`, `STAGING_SSH_HOST_KEY` (35b 9.3) y la huella de
  `infra/README.md`.
- **La IP reservada sobrevive** en los dos caminos.
- **Cambios de configuración en un host vivo**: se edita `host-setup.sh`, se copia y ejecuta igual que arriba y se
  verifica con `--phase host` y P10. Como cambiar `metadata["user_data"]` o `metadata["ssh_authorized_keys"]` fuerza el
  reemplazo de la instancia (supuesto S5, comprobado), la instancia lleva `ignore_changes = [metadata["user_data"],
  metadata["ssh_authorized_keys"]]`; nunca un cambio de configuración reemplaza la instancia.

- *Descartado:* `-replace` de la instancia (vuelve a la lotería de capacidad); crear la nueva antes de terminar la
  vieja (no cabe en 2/12 o cobraría).

### D9. Verificación: tests de plan, comprobador del plan, guardia mínimo y la fase `host`

Tres capas, cada una con lo que solo ella ve (debate PO-6):

**1. Tests de plan** (`tests/*.tftest.hcl`, `mock_provider "oci"`, `command = plan`, `mock_data` con valores por
defecto en cada fichero para que el plan no dependa de la cuenta, debate R18), ejecutados por `tf.sh check`: puertos
de la lista de seguridad, lista por defecto vacía, `prevent_destroy` efectivo, IP `RESERVED` sin efímera,
`is_preserve_boot_volume_enabled = false`, presupuesto y cuotas solo con sus interruptores, validaciones de variables,
`user_data` sin claves privadas y con el script en base64.

**2. `plan-check.mjs`** (`infra/staging/terraform/plan-check.mjs`), sobre `terraform show -json <plan>`, en **cada**
`tf.sh apply` (debate R2):

- falla ante cualquier acción `delete` o `replace` (`["delete","create"]` o `["create","delete"]`);
- falla ante cualquier cambio en `source_details` de la instancia, salvo con `--rebuild`;
- falla ante cualquier `delete` salvo con `--allow-delete <dirección>`, que **solo** acepta direcciones de recursos de
  `governance.tf` (`oci_limits_quota.*`, `oci_budget_*`) y una por opción (debate N13: apagar la gobernanza);
- falla si algún recurso del plan es de un tipo fuera de la lista de D1;
- falla si la configuración del plan no tiene
  `configuration.provider_config.oci.expressions.disable_auto_retries.constant_value == true` (debate C1);
- en un plan `--refresh-only` solo mira `resource_changes` (debe estar vacío de acciones), no `resource_drift`: la
  deriva de `source_details` tras una reconstrucción por consola es justo lo que ese plan registra (debate C2);
- **sobre el valor planificado** (debate PO-17, N3): exactamente una `oci_core_instance`, con `shape` =
  `VM.Standard.A1.Flex`, `ocpus` = 2, `memory_in_gbs` = 12, `boot_volume_vpus_per_gb` = 10 e
  `is_preserve_boot_volume_enabled` = false;
- imprime solo direcciones de recursos y acciones, nunca valores.

La versión del proveedor la fija el fichero de bloqueo (`init -lockfile=readonly`); los reintentos apagados los
comprueba `plan-check.mjs` sobre la configuración del plan, porque los tests de plan no ven el bloque `provider`
(debate C1, que corrige lo dicho en PO-17).

**3. Guardia del repositorio** (`tools/repo-checks/src/staging-terraform.check.mjs`), solo lo que ni los tests ni el
plan ven porque está en el texto o en el índice de git, comparando **sin comentarios**:

1. `git ls-files` con `*.tfstate*`, `*.tfvars` (salvo `.example`), `*.tfplan` o `.terraform/`, o `.gitignore` sin esos
   patrones;
2. `PRIVATE KEY` en cualquier fichero de `infra/staging/terraform/`; algo con forma de OCID (`ocid1.`) o de IPv4 en
   `terraform.tfvars.example`; nunca imprime el valor;
3. la forma literal: `shape = "VM.Standard.A1.Flex"`, `ocpus = 2`, `memory_in_gbs = 12`, `boot_volume_vpus_per_gb =
   10`;
4. **opcional y diferible** (debate PO-18; lo crítico lo cubren los tests y `plan-check.mjs`): estructura (debate R4):
   ningún `module`; ni `count`, `for_each` ni `dynamic` en la instancia; una sola
   `oci_core_instance`; un solo bloque `provider` y sin `alias`;
5. en `host-setup.sh`, dentro del bloque `main`: el paso de `iptables` va antes de Docker y de `fail2ban`, hay a lo
   sumo un `netfilter-persistent save` y va condicionado a que `iptables-save` no muestre cadenas `DOCKER*` ni `f2b-*`, no aparecen `netfilter-persistent
   reload` ni `restart`, y la marca de fin es lo último;
6. sintaxis de plantilla: el script se entrega con `filebase64("host-setup.sh")`, nunca con `templatefile`, y no
   contiene `%{`;
7. ningún `\r` en `*.tf`, `*.tftpl` ni `host-setup.sh` (debate R18);
8. tamaño: `metadata` codificado completo (script en base64, plantilla y claves) por debajo de 32 000 bytes (S9).

**Caché del guardia (debate R5):** el target `check-staging-terraform` lleva `cache: false`. Lo que vigila el punto 1
incluye ficheros ignorados o recién forzados al índice, que los `inputs` de Nx no garantizan ver; un verde
restaurado de la caché sería la señal falsa que ADR-048 §5 prohíbe. Lee pocos ficheros: no cachearlo cuesta
milisegundos.

**Fase `host` de la comprobación de solo lectura** (`check-host.sh --phase host`, `/lv:staging-check <ip> deploy
--phase host`), como `deploy`, con la clave del host fijada y sin `sudo`:

| id | Comprobación | Regla de corte |
|---|---|---|
| E9 | 27017, 6379 y 8080 cerrados desde fuera (existente) | **sí** |
| P1 | 80 y 443 no filtrados, clasificados por el error del sistema (debate C3): `timeout 6 bash -c 'exec 3<>/dev/tcp/<ip>/<puerto>' 2>&1` (como E9): «Connection refused» = OK; «No route to host», plazo agotado o cualquier otro error = FALLO. Alternativa, `nc -vz -w5`; `curl` solo como respaldo si ninguna de las dos está. Si en la plataforma del operador no se distingue el rechazo del ICMP de la imagen (lo prueba la tarea 2.6), P1 pasa a `INFO` y deja de ser regla de corte en esa plataforma | **sí** |
| H1 | SSH solo con clave (existente) | |
| P2 | `aarch64`, 2 CPU y `MemTotal` entre 11 y 12 GiB | |
| P3 | `cloud-init status --format json`: `status` = `done` y `errors` vacío (debate R10) | **sí** |
| P4 | `docker version`, `docker compose version`, `docker buildx version` | |
| P5 | `deploy` en `docker`, shell `/bin/bash` | |
| P6 | **textual**: `01-linkvault.conf` es el primero de `sshd_config.d` y tiene las cuatro líneas. El valor efectivo (`sudo sshd -T`) lo comprueba el owner aparte (tarea 3.5) | **sí** |
| P7 | `fail2ban` y `unattended-upgrades` activos y habilitados; `linkvault-metadata-guard.service` `active` (por `RemainAfterExit`) y habilitado; `linkvault-metadata-guard.timer` activo y habilitado; `linkvault-metadata-guard-recheck.service` no `failed` (N5) | **sí** |
| P8 | zona `UTC` | |
| P9 | `/srv/linkvault-staging` de `deploy` | |
| P10 | el `sha256` de `/usr/local/sbin/linkvault-host-setup.sh` es el de `--setup-sha` o, sin esa opción, el del `infra/staging/terraform/host-setup.sh` del árbol de trabajo (debate R1, PO-16) | |
| H4 | fuera de loopback solo escucha 22 (existente) | |
| H7 | el host llega a la dirección de metadatos (existente) | |

H8 (los contenedores no llegan a metadatos) sigue en la fase completa, con la pila arriba (35b 6.4).

- *Descartado:* `terraform plan` en CI con credenciales; `tflint`/`checkov`; `shellcheck` obligatorio (en local,
  opcional; entra con el job de 35c).

### D10. `cd-staging` no se lanza por cambios solo en `infra/staging/terraform/**`

Ese código no entra en ninguna imagen ni lo copia el despliegue. Hoy, con los secretos configurados, un push que solo
lo toque **desplegaría**, y en mitad del ensayo de reconstrucción sería el accidente que 35b prohíbe. Se suma al
`paths-ignore` (MODIFIED de «CD a staging omitido en fusiones solo de documentación»). `tools/repo-checks/**` no.

### D11. Dos tramos, y qué cambia en 35b

**Tramo 1, lo mínimo para crear el host** (debate PO-2): grupos 1-3 de `tasks.md` (código, `host-setup.sh`,
`host-key.sh`, `tf.sh`, `plan-check.mjs`, la fase `host`, un README mínimo) y la creación en la nube. La fase `host`
entra en el tramo 1 porque es la verificación de 3.5. **Tramo 2, con el host ya creado:** guardia del repositorio,
`paths-ignore`, documentación completa, reconstrucción y cierre.

35b sigue siendo el dueño de sus tareas; este change les añade una línea «Cómo se cumple» sin cambiar sus
verificaciones:

| Tarea de 35b | Se cumple con | La verificación de 35b |
|---|---|---|
| 5.2 instancia + IP | 3.3-3.4 | sin cambios |
| 5.3, 5.4, 5.5 | `host-setup.sh` + lista de seguridad (3.5-3.6) | sin cambios, más `--phase host` |
| 5.6 clave del host | `host-key.sh --from-file` (3.5) | sin cambios |
| 12.7 | unidad y temporizador `linkvault-metadata-guard` | sin cambios |
| 9.1-9.3 ensayo | D8 por consola (6.1-6.2) | sin cambios; 9.2 y la parte de `iptables` de 9.3 pasan a ser comprobación |
| 5.7 directorio fijo | `host-setup.sh` | sin cambios |
| 5.10 cuotas y presupuesto | `governance.tf` (3.8) | sin cambios |

**Fusión hasta 35c** (debate N12): mientras el job de CI de Terraform no exista, un PR que cambie
`infra/staging/terraform/**` solo se fusiona con `tf.sh check` corrido sobre su cabeza y su resultado citado en la
descripción del PR.

**Runbook de Oracle (debate PO-1):** el tramo 1 le añade un apartado «Crear el servidor con Terraform» como camino
**preferido**; §2.4 y §4-10 **siguen vigentes como camino alternativo** y no se marcan «no soportado» hasta que pasen
3.5 y 6.2. Solo entonces pasan a un anexo «Camino manual (sin Terraform)» (tarea 5.4).

### D12. Lo que no cambia

ADR-051 entero; el protocolo de capacidad; quién hace qué en la nube; la congelación de `main`; el despliegue por
`cd-staging` y `deploy.sh`; las verificaciones de 35b; la fase completa de `/lv:staging-check`; Brevo y el pago por
uso, que siguen siendo decisiones y pasos del owner.

## Supuestos a comprobar antes del primer `apply`

Se comprueban en la documentación del proveedor 9.15.0 (tarea 0.2) o en el primer `plan`/intento real, y se anotan
aquí con la fuente. Si alguno sale distinto, se corrige la decisión antes de seguir.

- **S1** `disable_auto_retries = true` desactiva los reintentos del proveedor ante `500`/`429` (D2, D7).
  - Comprobado (fuente: https://docs.oracle.com/iaas/Content/dev/terraform/troubleshooting.htm#automaticretries y
    https://github.com/oracle/terraform-provider-oci/blob/v9.15.0/internal/provider/provider.go,
    `internal/tfresource/retry.go` del mismo tag): la documentación dice que por defecto se reintentan errores como
    409, 429 y 500 hasta 2 o 10 minutos (máximo 9 reintentos) y que `retry_duration_seconds` se ignora con
    `disable_auto_retries = true`; en el código de 9.15.0 esa opción pone `ShortRetryTime` y `LongRetryTime` a 0, que
    son las duraciones por defecto de 429, 500 y los errores de red. Matices: (1) «Out of host capacity» llega como
    `500` (el código lo busca dentro de `case 500`), pero **9.15.0 ya no lo reintenta ni con los reintentos
    encendidos** (`retry.go` devuelve 0 si el mensaje contiene «Out of host capacity»), así que la justificación de D2
    («el proveedor reintenta… los 500, que es como responde Out of host capacity») es inexacta y la decisión sigue
    siendo válida para los demás `500`/`429`; (2) `retries_config_file` tiene prioridad sobre `disable_auto_retries`
    y no debe declararse; (3) los reintentos por consistencia eventual (`isRetriableByEc`) no dependen de esta opción.
- **S2** Cambiar `source_details.source_id` es una actualización en el lugar (D8, camino opcional).
  - Comprobado (fuente: https://github.com/oracle/terraform-provider-oci/blob/v9.15.0/website/docs/r/core_instance.html.markdown
    y `internal/service/core/core_instance_resource.go` del mismo tag): `source_details.source_id` es «(Updatable)»,
    sin `ForceNew` en el esquema, y la actualización la maneja el `Update` del recurso; la documentación aclara que
    solo se admite para imágenes Linux («Updates are supported only for linux Images»), que es el caso de D3. El
    ensayo real sigue siendo la tarea 6.3.
- **S3** Tras reemplazar el volumen de arranque, cloud-init ejecuta `user_data` completo (D8). Ensayo, tarea 6.2.
- **S4** Qué deja en el estado un `apply` que falla por capacidad: nada, o una instancia `tainted` (D7).
- **S5** Si cambiar `metadata.user_data` es una actualización en el lugar o fuerza reemplazo (D8).
  - Comprobado (fuente: https://github.com/oracle/terraform-provider-oci/blob/v9.15.0/internal/service/core/core_instance_resource.go
    y https://docs.oracle.com/en-us/iaas/Content/Compute/Tasks/updatinginstancemetada.htm): **fuerza reemplazo**. El
    recurso tiene un `CustomizeDiff` con `ForceNewIfChange("metadata", …)` que reemplaza la instancia si cambian
    `user_data` o `ssh_authorized_keys`, aunque la documentación del recurso marque `metadata` como «(Updatable)»; y
    Oracle dice que esas dos claves solo se fijan al lanzar y no se pueden actualizar. Rige la rama de D8:
    `ignore_changes = [metadata["user_data"]]` (y `metadata["ssh_authorized_keys"]` si la instancia la usa).
- **S6** Los nombres exactos de las cuotas (`standard-a1-core-count`, `standard-a1-memory-count`,
  `total-storage-gb`) en la región de origen (D1).
  - Comprobado (fuente: https://docs.oracle.com/iaas/Content/Quotas/Concepts/resourcequotas_topic-Compute_Quotas.htm,
    https://docs.oracle.com/en-us/iaas/Content/Quotas/Concepts/resourcequotas_topic-Block_Volume_Quotas.htm y
    https://docs.oracle.com/iaas/Content/Quotas/Concepts/quota_policy_syntax.htm): los tres nombres existen, en las
    familias `compute-core` (`standard-a1-core-count`), `compute-memory` (`standard-a1-memory-count`) y
    `block-storage` (`total-storage-gb`); la documentación no los distingue por región. Matiz: los tres tienen
    **alcance de dominio de disponibilidad**, y Oracle dice que una cuota de ese alcance sin `where request.ad` se
    asigna **a cada dominio**: «to 2» sin condición permite 2 OCPU por dominio, no 2 en total. Impacto: D1 y el caso
    `quota_limits_a1_to_2_ocpu_and_12_gb` de la tarea 1.5 tienen que fijar el dominio (`where request.ad = …`) y
    poner a cero los otros, o aceptar el límite por dominio.
- **S7** `auth = "SecurityToken"` con `oci session authenticate` funciona con 9.15.0 sin otra configuración (D2).
  - Comprobado (fuente: https://docs.oracle.com/en-us/iaas/Content/API/SDKDocs/terraformproviderconfiguration.htm y
    https://github.com/oracle/terraform-provider-oci/blob/v9.15.0/internal/provider/provider.go): con `auth =
    "SecurityToken"` el proveedor exige `config_file_profile` y `region` en el bloque `provider` (que D2 y la tarea
    1.1 ya pasan por variable) y lee el perfil de `~/.oci/config`, donde lo deja `oci session authenticate`; nada
    más. El token dura una hora: una sesión más larga necesita `oci session refresh`.
- **S8** Crear un compartimento o una VCN con un nombre ya usado devuelve `409` y no crea un duplicado (D7, Q5).
- **S9** El límite de tamaño de `user_data` de Oracle (32 KB) y si se mide antes o después del base64 (D4).
  - Comprobado (fuente: https://docs.oracle.com/en-us/iaas/tools/python/2.96.1/api/core/models/oci.core.models.LaunchInstanceDetails.html
    y https://github.com/oracle/terraform-provider-oci/blob/v9.15.0/website/docs/r/core_instance.html.markdown): el
    límite es de **32 000 bytes** (no 32 768) para el tamaño **conjunto** de `metadata` y `extendedMetadata`, no solo
    de `user_data`; y `user_data` va dentro de `metadata` ya codificado en base64, así que lo que cuenta es el valor
    **después** del base64, sumado a `ssh_authorized_keys` y a las demás claves. La documentación no lo dice con
    esas palabras; el primer `apply` (tarea 3.3) lo confirma. Impacto: el umbral de la tarea 1.6 («decodificado… por
    debajo de 30 KB») y el guardia de D9 tienen que medir el `metadata` codificado completo contra 32 000 bytes (el
    texto sin codificar admite unos 23 KB menos las claves públicas).
- **S10** La imagen Ubuntu 24.04 `aarch64` de Oracle trae `netfilter-persistent` y un `REJECT` en INPUT (D4).
- **S11** Docker no vacía `DOCKER-USER` al reiniciarse; el temporizador cubre el caso de que sí (D4).
- **S12** Tras «Replace boot volume» en la consola, un plan `--refresh-only` registra el nuevo `source_id` y tamaño
  del volumen en el estado, y con esos valores copiados a `terraform.tfvars` el plan normal sale sin cambios (D8).
  Ensayo, tarea 6.1.

## Risks / Trade-offs

- **R1 [Un `apply` mal revisado borra o reemplaza algo]** → `prevent_destroy` en instancia e IP, `plan-check.mjs` en
  cada `apply`, y `tf.sh` que solo aplica planes guardados y comprobados.
- **R2 [La clave de API de OCI equivale a administrar el tenancy y no pide MFA]** → una por sesión, creada desde la
  consola con MFA y borrada al terminar; ninguna activa antes de pagar por uso; los agentes no leen `~/.oci/**`.
- **R3 [El estado o `terraform.tfvars` se pierden]** → copia tras cada sesión; recuperación por `import` en el anexo.
- **R4 [Docker cambia de cortafuegos o vacía `DOCKER-USER`]** → la unidad falla en voz alta y el temporizador cada
  5 min la repite; P7 y H8 lo detectan (debate R11).
- **R5 [El orden de `host-setup.sh` se degrada]** → guardia, punto 5.
- **R6 [Una actualización del primer arranque rompe algo, o el candado de `apt` lo frena]** → `DPkg::Lock::Timeout`,
  marca de fin solo en éxito, P3; si falla, se reconstruye.
- **R7 [Con reintentos apagados, un `apply` falla por consistencia eventual]** → repetirlo a mano es seguro y es un
  intento humano, no un bucle.
- **R8 [El primer `plan` choca con recursos o políticas creados a mano]** → Q5 y S8.
- **R9 [El camino Terraform de reconstrucción no funciona (S2)]** → el principal es la consola.
- **R10 [Se publica un dato de la cuenta]** → guardia, puntos 1-2; `plan-check.mjs` no imprime valores.
- **R11 [Terraform retrasa el host]** → Q6: dos sesiones con problemas de código, herramienta o cuenta, y vuelta al
  runbook manual sin rehacer nada; la falta de capacidad no consume ese plazo.
- **R12 [Una clave de API vive días durante el protocolo de capacidad]** → solo con la cuenta gratuita, tope de 3 días
  y borrado obligatorio al crear el host, al agotar el protocolo o antes de pagar por uso (PO-14).

## Open Questions

- **Q1 [bloqueante para `/opsx:apply`] ¿Cómo entra este change en la fila 35 y cuándo se fusiona?** `main` está
  congelado entre PR-1b y PR-2 de 35b, y el change toca `infra/`, `tools/repo-checks` y una línea de
  `cd-staging.yml`, así que no es de la clase de ADR-055 §1.
  - (a) Como **enmienda de 35b dentro de la fila 35**, fusionada en una ventana propia autorizada por el owner antes
    de 35b 6.1 (sin secretos, el push no despliega), o en la de PR-2 si 6.1 ya ocurrió.
  - (b) Fusionar junto con PR-2.
  - (c) Esperar a cerrar la fila 35 y seguir con el runbook manual.

  **Recomendación: (a).** En cualquier caso **el `apply` puede hacerse desde la rama antes de la fusión** (debate
  PO-7): la fusión no está en la ruta crítica del host. Lo de 35b 6.3 es la Q7.

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q1 = (a).
- **Q2 [no bloqueante] ¿Cuándo entran cuotas y presupuesto?**
  - (a) Con la decisión de 35b 5.10: `governance_enabled` al decidir (sea sí o no), `payg_budget_enabled` solo si la
    decisión es pasar a pago por uso, en el mismo momento de convertir la cuenta (D1).
  - (b) Las cuotas ya en el primer `apply`.
  - (c) Todo en la consola, como la fase 1.

  **Recomendación: (a).** El primer `apply` queda mínimo y las cuotas llegan cuando la cuenta puede empezar a cobrar.

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q2 = (a).
- **Q3 [no bloqueante] ¿`fmt`/`validate`/`test` en CI ya?**
  - (a) Job `terraform-static` en `ci.yml` ahora.
  - (b) Diferirlo a 35c, con el workflow reutilizable; mientras tanto, `tf.sh check` en local en cada sesión y el
    guardia de `repo-checks` en CI.

  **Recomendación: (b)** (debate PO-8): no toca `ci.yml` con `main` congelado ni choca con 35c, y quien ejecuta
  Terraform es una sola persona que ya corre `tf.sh check` antes de cada `plan`.

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q3 = (b).
- **Q4 [bloqueante para el primer `apply` (tarea 3.1)] ¿Dónde vive el estado?**
  - (a) Local en la PC del owner fuera del repositorio, con copia junto a la de `.env.staging` (D6).
  - (b) Bucket de Object Storage de la misma cuenta.
  - (c) HCP Terraform.

  **Recomendación: (a).** (b) comparte el riesgo de reclamación de la cuenta.

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q4 = (a).
- **Q5 [no bloqueante] ¿Hay algo creado a mano en la cuenta?** Compartimento, VCN, instancia, IP reservada, **y
  también cuotas o presupuesto** (debate R12).
  - (a) Nada: el primer `apply` crea todo.
  - (b) Sí: se importa con bloques `import` locales (anexo del README) antes del `apply`; las cuotas o el presupuesto
    hechos a mano se importan o se borran en la consola antes de encender `governance_enabled`.

  **Recomendación:** responder con lo que muestre la consola; sin respuesta, (a), y si el primer `plan` propone crear
  algo que ya existe, se detiene y se pasa a (b).

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q5 = (a): nada creado a mano; si el primer `plan` propone crear algo que ya exista, se importa.
- **Q6 [bloqueante para 3.1] ¿Hasta cuándo se insiste con Terraform?** (debate PO-1)
  - (a) Plazo: **dos sesiones del owner desde 3.1 con problemas de código, herramienta o cuenta** (debate PO-13, N10):
    S1 resulta falso, `tf.sh check` o `tf.sh plan` no pasan, la autenticación falla, o `plan-check.mjs` da rojo sin
    una causa clara. Si al terminar la segunda sesión con uno de esos problemas no hay host, se vuelve al runbook
    manual **sin rehacer nada**: si Terraform ya creó la red, el camino manual usa **su** VCN y **su** lista
    `linkvault-staging`, no la por defecto (nota en §4 y §7 del runbook, tarea 2.9), y un host creado a mano después
    se importa antes del tramo 2 (anexo del README). **«Out of host capacity» no consume este plazo**: se sigue el
    protocolo de 35b 5.2 con Terraform hasta agotarlo, y agotarlo lleva a la regla de corte 1, no al runbook manual,
    que tendría el mismo problema.
  - (b) Sin plazo: Terraform hasta que salga.

  **Recomendación: (a).** El host es la ruta crítica de 35b; este change no puede retrasarlo por sus propios fallos, y
  la falta de capacidad no es uno de ellos.

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q6 = (a).
- **Q7 [bloqueante antes del 2026-12-07] ¿Cómo se hace el primer despliegue de 35b (6.3)?** (debate PO-15, antes en Q1
  por R19). **Se le pregunta al owner ahora, aparte de la aprobación del change** (debate PO-19); la sesión principal
  anota su respuesta en 35b 6.3 y en «Plazo que corre» de `RUNBOOK-DESPLIEGUE.md`, y la tarea 0.3 solo lo comprueba. La corrida `42344081533` del PR-1b solo se puede relanzar hasta el **2026-12-07**, y el host no estará
  antes.
  - (a) Usar la alternativa escrita de 35b 6.3: `cd-staging` a mano sobre `main` fuera del modo de prueba, cuando el
    host y los secretos existan. Desde esa corrida cuentan los 30 días de 9.4 y 11.6.
  - (b) Intentar tener host y secretos antes del 2026-12-07 para relanzar la corrida original.

  **Recomendación: (a).** **Si no se decide antes del 2026-12-07**, la corrida vence y queda solo (a) de hecho, pero
  sin anotar en 35b ni en `RUNBOOK-DESPLIEGUE.md` qué corrida es la de referencia para los plazos de 9.4 y 11.6.

  Respuesta del owner (2026-12-03): «Q7 aprobada: usar cd-staging a mano sobre main». Q7 = (a); anotada en 35b 6.3 y en «Plazo que corre» por el PR #107.
- **Q8 [no bloqueante, sugerencia al owner] ¿Una regla de denegación de `~/.oci/**`?** (debate N11) El change no
  edita ninguna configuración de permisos. Se sugiere al owner sumar, por su cuenta, una regla que deniegue la lectura
  de `~/.oci/**` en la configuración de permisos de Claude Code, como ya ocurre con `.env*`.
  - (a) La suma el owner.
  - (b) No: basta con la instrucción del README.

  **Recomendación: (a).** Una instrucción se puede pasar por alto; una denegación no.

  Respuesta del owner (2026-12-03): «Aprobado, Q1 a Q6 y Q8 en las recomendaciones». Q8 = (a): la regla de denegación la agrega el owner en su configuración.

## Debate ronda 1

Critic: P0 = 0, 10 P1, 9 P2. Business: V0 = 3. Decisiones de la sesión principal como `reflect` (2026-12-03).

| id | origen | decisión | motivo |
|---|---|---|---|
| PO-1 | business (V0) | aceptado: Q6 bloqueante, plazo de dos sesiones y vuelta al manual sin rehacer; el runbook manual sigue vigente hasta 3.5 y 6.2 (D11) | Terraform no puede retrasar el host |
| PO-2 | business (V0) | aceptado: tareas en dos tramos (D11) | lo mínimo para crear el host va primero |
| PO-3 | business (V0) | aceptado, adaptado con R6 y PO-5: clave de API por sesión, ninguna activa antes de pagar por uso, `SecurityToken` opcional (S7), agentes sin `~/.oci/**` (D2) | una clave permanente equivale al tenancy sin MFA |
| PO-4 | business | aceptado: Non-Goals, `proposal.md` y fila 47 dicen que no desbloquea Brevo ni el pago por uso y que la capacidad sigue manual | expectativas honestas |
| PO-5 | business | aceptado: CLI `oci` opcional; historial copiado de la consola + `host-key.sh --from-file`; 3.1 verifica con un `plan` (D2, D5) | una herramienta menos para el owner |
| PO-6 | business | aceptado: el guardia solo vigila lo que no ven los tests ni el plan (D9) | evitar comprobaciones duplicadas |
| PO-7 | business | aceptado: Q1 aclara que el `apply` puede hacerse desde la rama | la fusión no está en la ruta crítica |
| PO-8 | business | aceptado: Q3 recomienda (b), job diferido a 35c; `tf.sh check` en local | no tocar `ci.yml` con `main` congelado |
| PO-9 | business | aceptado: `governance.tf` con la decisión de 5.10; Q2 reescrita (D1) | primer `apply` mínimo |
| PO-10 | business | aceptado: reconstrucción principal por consola; Terraform opcional, probado una vez (D8) | es la de 35b D14 y no depende de S2 |
| PO-11 | business | aceptado: «si algo sale raro» primero; `import` y `state rm` a un anexo (D6) | el camino normal sin procedimientos de recuperación |
| PO-12 | business | aceptado: E9, P1, P3, P6 y P7 son regla de corte (D9) | son las que dejan un host inseguro o a medias |
| R1 | critic | aceptado: toda reconstrucción termina con el `host-setup.sh` actual por `scp` y `sudo bash`; P10 `--setup-sha` (D8, D9) | el `user_data` de la instancia puede ser viejo |
| R2 | critic | aceptado: `plan-check.mjs` en cada `apply`, `--rebuild` para `source_details`; `terraform.tfvars` se copia con el estado (D6, D9) | revisar el plan no puede depender de la atención |
| R3 | critic | aceptado: `is_preserve_boot_volume_enabled = false` literal con test; opción nombrada en consola; revisar volúmenes huérfanos tras cada intento fallido (D1, D8) | un volumen huérfano consume cupo gratuito |
| R4 | critic | aceptado: el guardia rechaza `module`, `count`/`for_each`/`dynamic` en la instancia, más de una instancia, `alias` o más de un `provider`, sin comentarios; `precondition` de región de origen (D1, D9) | un literal se puede esquivar con estructura |
| R5 | critic | aceptado: `cache: false` en el target del guardia (D9) | los `inputs` no garantizan ver ficheros ignorados |
| R6 | critic | ver PO-3 | — |
| R7 | critic | aceptado: `tf.sh` niega `plan`/`apply` con el estado dentro del repositorio; supuesto S8 del `409` (D6, D7) | el estado no debe poder caer en el repositorio |
| R8 | critic | aceptado: `write_files` con `encoding: b64` y `filebase64()`, claves en `/etc/linkvault/host-setup.env`; el guardia prohíbe plantilla en el script (D4, D9) | `${…}` de bash choca con `templatefile` |
| R9 | critic | aceptado: `save` solo sin `dockerd`; con Docker, edición idempotente de `rules.v4` con `iptables-restore --test` e `-I` en vivo; prohibidos `reload`/`restart` (D4) | reejecutar el script no debe guardar cadenas de Docker |
| R10 | critic | aceptado: `DPkg::Lock::Timeout=600`; marca `LINKVAULT-HOST-SETUP-OK` solo en éxito; P3 con JSON; caso `fails_with_setup_error` (D4, D5, D9) | distinguir un primer arranque fallido de uno terminado |
| R11 | critic | aceptado: temporizador cada 5 min y `After=netfilter-persistent.service`; anotado en R4 | la cadena puede vaciarse sin reiniciar Docker |
| R12 | critic | aceptado: S8-S11 nuevos (S7 lo ocupa PO-3), el script falla sin `REJECT`, el guardia mide el tamaño de `user_data`, escenario «Estado perdido» = sin `destroy` ni `replace`, Q5 con cuotas y presupuesto | supuestos explícitos |
| R13 | critic | aceptado: `fault_domain` opcional; el README distingue `LimitExceeded`/`QuotaExceeded` de capacidad; `depends_on` sobre la cuota sin efecto mientras no exista (D1, D7) | no reintentar un error que no es de capacidad |
| R14 | critic | aceptado: P1 con `curl --connect-timeout`, probada desde Windows; P6 textual y `sshd -T` aparte; P3 como R10 (D9) | comprobaciones sin `sudo` y portables |
| R15 | critic | aceptado: `ssh`/`scp` de 3.6 y 6.2 con `StrictHostKeyChecking=yes`, `UserKnownHostsFile=<tmp>` y el sha del script (D8) | nunca confiar en la primera conexión |
| R16 | critic | aceptado: 3.1 crea la clave de despliegue, la pública a `terraform.tfvars` y la huella a `infra/README.md` | la necesita el primer arranque |
| R17 | critic | aceptado: el guardia, la fase `host` y el runbook en tareas más chicas; en la creación, una sesión de 45 min por tarea con nota acumulada | tareas de menos de una hora |
| R18 | critic | adaptado: `mock_data` por defecto en cada test; el guardia rechaza `\r` y mira el orden en `main`; `shellcheck` diferido con el job (local, opcional) | coherente con PO-8 |
| R19 | critic | aceptado: línea en Q1 sobre 35b 6.3 y el plazo del 2026-12-07 | el plazo vence antes que el host |


## Debate ronda 2

Critic: P0 = 0 (N1-N13). Business: V0 = 1 (PO-13 a PO-18). Decisiones de la sesión principal como `reflect`
(2026-12-03), sobre `d9f8be1a`.

| id | origen | decisión | motivo |
|---|---|---|---|
| PO-13 | business (V0) | aceptado con N10: Q6 solo por problemas de código, herramienta o cuenta; la falta de capacidad sigue el protocolo de 35b 5.2 con Terraform y no consume el plazo; 3.4 corregida | el runbook manual tendría el mismo problema de capacidad |
| PO-14 | business | aceptado: durante el protocolo de capacidad y solo con la cuenta gratuita, la clave de API puede vivir hasta 3 días; borrado obligatorio al crear el host, al agotar el protocolo o antes de pago por uso; `SecurityToken` exige la CLI (D2, R12, 3.7) | crear una clave por intento era fricción sin beneficio en ese tramo |
| PO-15 | business | aceptado: la decisión sobre 35b 6.3 sale de Q1 y pasa a Q7, con fecha y consecuencia de no decidir | es una decisión distinta, con plazo propio |
| PO-16 | business | aceptado: sin `--setup-sha`, P10 compara con el `host-setup.sh` del árbol de trabajo (D9) | un argumento menos que olvidar |
| PO-17 | business | conciliado con N3: `plan-check.mjs` deja proveedor y reintentos (lock y tests) y exige sobre el valor planificado una sola instancia con la forma, el rendimiento y el no conservar; `tf.sh plan` corre `check` antes (D6, D9; 2.3, 2.4) | cada comprobación donde ve el dato real |
| PO-18 | business | aceptado: el guardia estructural (4.2) es opcional y diferible (D9) | lo crítico lo cubren tests y `plan-check.mjs` |
| N1 | critic | aceptado: `main` se instala a sí mismo en `/usr/local/sbin/linkvault-host-setup.sh` si `$0` es otra ruta; caso en 2.2 (D4) | P10 tiene que mirar el script que corrió |
| N2 | critic | aceptado: en 6.1, imagen y tamaño de la consola a `terraform.tfvars` antes de `tf.sh plan --refresh-only`; caso en 2.3; nunca `--rebuild` tras una reconstrucción por consola (D6, D8) | evitar que el plan siguiente reemplace el disco recién hecho |
| N3 | critic | ver PO-17; casos `rejects_shape_change` y `rejects_second_instance` en 2.4 | — |
| N4 | critic | aceptado: P1 OK solo con código 7 y «refused»; caso con `REJECT --reject-with icmp-host-prohibited` que da FALLO; si la plataforma no distingue, P1 = INFO (D9, 2.6) | el código 7 solo no distingue el ICMP de la imagen |
| N5 | critic | aceptado: dos unidades (`…-guard.service` con `RemainAfterExit=yes` y `…-guard-recheck.service` con `Requisite=docker.service`, disparada por el temporizador); P7 según eso (D4, D9, 2.2) | un `oneshot` con `RemainAfterExit` no se repite desde un temporizador |
| N6 | critic | aceptado: `tf.sh` normaliza con `cygpath -m` y rechaza rutas dentro de cualquier work tree de git; casos `C:\`, `/c/` y checkout principal (D6, 2.3) | en Windows la misma ruta tiene tres formas |
| N7 | critic | aceptado: `trap … ERR` escribe `LINKVAULT-HOST-SETUP-FAILED step=<n>`; `host-key.sh` falla si la ve (D4, D5) | el historial tiene que decir qué falló |
| N8 | critic | aceptado: validación `^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$` sin comentario, lectura línea a línea sin `source`, rotación de la clave de `deploy` en el README (D4, D6) | un valor malformado no debe ejecutarse como shell |
| N9 | critic | aceptado: `save` solo si `iptables-save` no muestra cadenas `DOCKER*` ni `f2b-*`; si las hay, edición del fichero (D4) | `fail2ban` también añade cadenas |
| N10 | critic | ver PO-13; nota en §4 y §7 del runbook manual sobre la VCN y la lista de Terraform; un host manual se importa antes del tramo 2 (2.9) | no duplicar la red |
| N11 | critic | adaptado: sugerencia al owner (Q8) de una regla de denegación de `~/.oci/**` en sus permisos de Claude Code; el change no edita permisos | la configuración de permisos es del owner |
| N12 | critic | aceptado: hasta 35c, un PR que cambie `infra/staging/terraform/**` se fusiona solo con `tf.sh check` corrido y citado en el PR (D11, ADR-073, fila 47) | sin job de CI, la comprobación tiene que dejar rastro |
| N13 | critic | aceptado: `--allow-delete <dirección>` limitado a recursos de `governance.tf`, con caso (D9, 2.4) | apagar la gobernanza no debe obligar a saltarse `plan-check.mjs` |

## Debate ronda 3

Critic: P0 = 0. Business: V0 = 0. Última ronda; decisiones de la sesión principal como `reflect` (2026-12-03), sobre
`e8d69a10`.

| id | origen | decisión | motivo |
|---|---|---|---|
| C1 | critic | aceptado: `plan-check.mjs` vuelve a exigir `disable_auto_retries.constant_value == true` en la configuración del plan, con el caso `rejects_auto_retries_enabled` en 2.4; corregido el párrafo de D9 | los tests de plan no ven el bloque `provider`, y así coincide con el escenario de la spec |
| C2 | critic | aceptado: 6.1 en orden inverso (refresco primero, después `terraform.tfvars` con lo que quedó en el estado, al final el plan sin cambios); S12 nuevo; en un plan `--refresh-only`, `plan-check.mjs` solo mira `resource_changes` (caso `accepts_refresh_only_with_source_drift`) | los valores reales están en el estado, no en la memoria de la consola |
| C3 | critic | aceptado: P1 clasifica por el error del sistema con `/dev/tcp` (como E9), `nc` como alternativa y `curl` como respaldo; 2.6 prueba rechazo, `REJECT` con ICMP y plazo desde Windows y desde Linux | el código 7 de curl no distingue los casos en todas las plataformas |
| C4 | critic | aceptado: `set -Eeuo pipefail` y `STEP` antes de cada paso; 2.2 lo verifica en un contenedor con un paso que falla a propósito | sin `-E` el `trap … ERR` no se hereda en funciones |
| PO-19 | business | aceptado: Q7 se le pregunta al owner ahora, aparte de la aprobación; la sesión principal anota la respuesta y 0.3 solo comprueba que esté | el plazo del 2026-12-07 no espera a la aprobación del change |

CONVERGENCIA: SI
