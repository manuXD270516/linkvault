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
  da un host en dos sesiones, se vuelve al runbook manual sin rehacer nada (Q6).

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
mientras la cuota no exista (`count = 0`).

- *Descartado:* cuotas en el primer `apply`. Más superficie en la sesión crítica, y en la cuenta gratuita un error de
  forma ya falla al crear.
- *Descartado:* NSG en vez de lista de seguridad; dos raíces de Terraform con estados separados (un operador, un
  host; `prevent_destroy` y `plan-check.mjs` cubren lo que importa).

### D2. Proveedor, versión y autenticación por sesión

- `required_providers { oci = { source = "oracle/oci", version = "9.15.0" } }`, **exacto**, un solo bloque `provider`
  sin `alias`. `required_version` exacto (la última 1.x estable el día de la tarea 1.1), escrito también en
  `.terraform-version`, que lee `tf.sh`.
- `.terraform.lock.hcl` **versionado**, con hashes para `windows_amd64`, `linux_amd64` y `linux_arm64`.
- **Reintentos del proveedor apagados:** `disable_auto_retries = true`. El proveedor reintenta por defecto ciertos
  errores durante minutos, entre ellos los `500`, que es como responde «Out of host capacity» (supuesto S1).
- **Autenticación: una clave de API por sesión** (debate PO-3, R6). Antes de cada sesión de `plan`/`apply`, el owner
  crea una clave de API en la consola (*My profile → API keys*; entrar a la consola exige MFA), la deja en
  `~/.oci/` con su perfil y, **al terminar la sesión, la borra en la consola** y borra el fichero. La tarea que cierra
  cada sesión lo verifica (en la consola no queda ninguna clave de API activa), y **antes de pasar a pago por uso es
  obligatorio que no quede ninguna**. Así la clave, que equivale a administrar el tenancy y no pide MFA, vive horas y
  no meses.
- **Opción:** `auth = "SecurityToken"` con `oci session authenticate` (token de sesión de una hora obtenido por el
  navegador con MFA), para quien ya tenga la CLI `oci` instalada (supuesto S7). No es el camino por defecto porque
  exige la CLI (PO-5).
- **La CLI `oci` es opcional** (PO-5). Nada del camino por defecto la necesita: la clave del host sale del historial
  copiado desde la consola web (D5) y la comprobación de credenciales es un `plan` que lee los dominios de
  disponibilidad.
- **Los agentes no leen `~/.oci/**`**: lo dice el README de Terraform, y se suma a la lista de lecturas prohibidas de
  la sesión cuando se trabaje este change.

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
  claves **públicas**.
- `runcmd`: ejecutar el script. Nada más.
- Tamaño: el `user_data` codificado no supera el límite de Oracle (32 KB, supuesto S9); el guardia mide el script y la
  plantilla (D9).

**El script** (`infra/staging/terraform/host-setup.sh`) tiene `set -euo pipefail`, una función `main` que llama a los
pasos en orden, una línea de registro por paso y, para `apt`, `-o DPkg::Lock::Timeout=600` (debate R10: en el primer
arranque `unattended-upgrades` puede tener el candado). Cada paso comprueba antes de cambiar, así que se puede volver
a ejecutar en un host vivo. **Orden**, vigilado por el guardia dentro del bloque `main`:

1. UTC.
2. `apt-get update` y `full-upgrade` no interactivos.
3. **`iptables` INPUT 80/443** (debate R9 y R12):
   - el script **falla** si INPUT no tiene un `REJECT` (la imagen no es la esperada, supuesto S10);
   - si faltan, inserta `ACCEPT` de TCP 80 y 443 con estado `NEW` justo antes del primer `REJECT` (posición calculada);
   - **si `dockerd` no está instalado**, `netfilter-persistent save` (primer arranque: es el único momento seguro);
   - **si Docker ya está instalado** (reejecución en un host vivo), no hay `save`: edita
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
    - `linkvault-metadata-guard.service`: `Type=oneshot`, `After=docker.service netfilter-persistent.service`,
      `Requires=`/`PartOf=`/`WantedBy=docker.service`; `ExecStart` comprueba con `iptables -C DOCKER-USER -d
      169.254.169.254/32 -j DROP` e inserta con `-I` solo si falta; falla si la cadena no existe;
    - `linkvault-metadata-guard.timer` cada 5 minutos, que repite la unidad por si algo vació la cadena sin reiniciar
      Docker (supuesto S11);
    - nunca `netfilter-persistent save`.
11. **Marca de fin:** solo si todo lo anterior terminó bien, el script escribe `LINKVAULT-HOST-SETUP-OK sha256=<sha
    del propio script>` en `/dev/console` (debate R10). Un fallo en cualquier paso termina el script con `set -e` sin
    escribirla, y cloud-init lo registra como error.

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
2. falla si el historial muestra un error de cloud-init o de la marca de error del script (`fails_with_setup_error`);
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
  - `tf.sh plan` y `tf.sh apply`: **se niegan** si la ruta del estado configurado está dentro del repositorio o no
    está configurada, o si la versión de `terraform` no es la de `.terraform-version`; `plan` siempre con `-out`, y
    `apply` solo de un plan guardado que haya pasado `plan-check.mjs` (D9);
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
  perder el estado, `state rm` de una instancia `tainted`) van a un **anexo** del README, no al camino normal.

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
Ubuntu 24.04 `aarch64` y la opción **«Preserve the boot volume»** desmarcada (debate R3); después `tf.sh` con
`apply -refresh-only` para que el estado vea el disco nuevo, y un `plan` que tiene que salir sin cambios.

**Siempre al final (debate R1):** el disco nuevo vuelve a ejecutar el `user_data` de la instancia, que puede ser más
viejo que el `host-setup.sh` de la rama. Por eso **toda** reconstrucción termina copiando el `host-setup.sh` actual con
`scp` (con `StrictHostKeyChecking=yes` y `UserKnownHostsFile=<tmp>` con la clave nueva ya fijada, debate R15) y
ejecutándolo con `sudo bash`, y la fila P10 (`--setup-sha <sha256>`) comprueba que el script instalado en el host es
el de ese commit.

**Camino opcional, por Terraform, probado una vez:** cambiar `image_ocid` a una imagen más nueva y `tf.sh plan
--rebuild`. Si el plan muestra `oci_core_instance.staging` con `source_details` como «update in-place» (supuesto S2),
`tf.sh apply` lo aplica; si dice «must be replaced», `prevent_destroy` lo detiene y se usa la consola.
`plan-check.mjs` rechaza cualquier cambio en `source_details` **sin** `--rebuild`.

- `prevent_destroy = true` en la instancia y la IP: un plan que destruya o reemplace cualquiera de las dos falla.
- **Lo que cambia siempre:** la clave del host → `host-key.sh`, `STAGING_SSH_HOST_KEY` (35b 9.3) y la huella de
  `infra/README.md`.
- **La IP reservada sobrevive** en los dos caminos.
- **Cambios de configuración en un host vivo**: se edita `host-setup.sh`, se copia y ejecuta igual que arriba y se
  verifica con `--phase host` y P10. Si `metadata` no se actualiza en el lugar (supuesto S5), `ignore_changes =
  [metadata["user_data"]]`; nunca un cambio de configuración reemplaza la instancia.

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
- falla si algún recurso del plan es de un tipo fuera de la lista de D1;
- falla si la configuración del plan no fija el proveedor en `9.15.0` o no tiene `disable_auto_retries = true`;
- imprime solo direcciones de recursos y acciones, nunca valores.

**3. Guardia del repositorio** (`tools/repo-checks/src/staging-terraform.check.mjs`), solo lo que ni los tests ni el
plan ven porque está en el texto o en el índice de git, comparando **sin comentarios**:

1. `git ls-files` con `*.tfstate*`, `*.tfvars` (salvo `.example`), `*.tfplan` o `.terraform/`, o `.gitignore` sin esos
   patrones;
2. `PRIVATE KEY` en cualquier fichero de `infra/staging/terraform/`; algo con forma de OCID (`ocid1.`) o de IPv4 en
   `terraform.tfvars.example`; nunca imprime el valor;
3. la forma literal: `shape = "VM.Standard.A1.Flex"`, `ocpus = 2`, `memory_in_gbs = 12`, `boot_volume_vpus_per_gb =
   10`;
4. estructura (debate R4): ningún `module`; ni `count`, `for_each` ni `dynamic` en la instancia; una sola
   `oci_core_instance`; un solo bloque `provider` y sin `alias`;
5. en `host-setup.sh`, dentro del bloque `main`: el paso de `iptables` va antes de Docker y de `fail2ban`, hay a lo
   sumo un `netfilter-persistent save` y va condicionado a que no haya `dockerd`, no aparecen `netfilter-persistent
   reload` ni `restart`, y la marca de fin es lo último;
6. sintaxis de plantilla: el script se entrega con `filebase64("host-setup.sh")`, nunca con `templatefile`, y no
   contiene `%{`;
7. ningún `\r` en `*.tf`, `*.tftpl` ni `host-setup.sh` (debate R18);
8. tamaño: script en base64 + plantilla por debajo de 30 KB (margen sobre el límite de S9).

**Caché del guardia (debate R5):** el target `check-staging-terraform` lleva `cache: false`. Lo que vigila el punto 1
incluye ficheros ignorados o recién forzados al índice, que los `inputs` de Nx no garantizan ver; un verde
restaurado de la caché sería la señal falsa que ADR-048 §5 prohíbe. Lee pocos ficheros: no cachearlo cuesta
milisegundos.

**Fase `host` de la comprobación de solo lectura** (`check-host.sh --phase host`, `/lv:staging-check <ip> deploy
--phase host`), como `deploy`, con la clave del host fijada y sin `sudo`:

| id | Comprobación | Regla de corte |
|---|---|---|
| E9 | 27017, 6379 y 8080 cerrados desde fuera (existente) | **sí** |
| P1 | 80 y 443 no filtrados: `curl --connect-timeout 5` contra cada puerto termina en «connection refused» (código 7), no en plazo agotado ni «no route to host» (debate R14; probado desde Windows en la tarea 2.6) | **sí** |
| H1 | SSH solo con clave (existente) | |
| P2 | `aarch64`, 2 CPU y `MemTotal` entre 11 y 12 GiB | |
| P3 | `cloud-init status --format json`: `status` = `done` y `errors` vacío (debate R10) | **sí** |
| P4 | `docker version`, `docker compose version`, `docker buildx version` | |
| P5 | `deploy` en `docker`, shell `/bin/bash` | |
| P6 | **textual**: `01-linkvault.conf` es el primero de `sshd_config.d` y tiene las cuatro líneas. El valor efectivo (`sudo sshd -T`) lo comprueba el owner aparte (tarea 3.5) | **sí** |
| P7 | `fail2ban`, `unattended-upgrades`, `linkvault-metadata-guard.service` y `.timer` activos y habilitados | **sí** |
| P8 | zona `UTC` | |
| P9 | `/srv/linkvault-staging` de `deploy` | |
| P10 | con `--setup-sha <sha>`: el `sha256` de `/usr/local/sbin/linkvault-host-setup.sh` es el dado (debate R1) | |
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
- **S2** Cambiar `source_details.source_id` es una actualización en el lugar (D8, camino opcional).
- **S3** Tras reemplazar el volumen de arranque, cloud-init ejecuta `user_data` completo (D8). Ensayo, tarea 6.2.
- **S4** Qué deja en el estado un `apply` que falla por capacidad: nada, o una instancia `tainted` (D7).
- **S5** Si cambiar `metadata.user_data` es una actualización en el lugar o fuerza reemplazo (D8).
- **S6** Los nombres exactos de las cuotas (`standard-a1-core-count`, `standard-a1-memory-count`,
  `total-storage-gb`) en la región de origen (D1).
- **S7** `auth = "SecurityToken"` con `oci session authenticate` funciona con 9.15.0 sin otra configuración (D2).
- **S8** Crear un compartimento o una VCN con un nombre ya usado devuelve `409` y no crea un duplicado (D7, Q5).
- **S9** El límite de tamaño de `user_data` de Oracle (32 KB) y si se mide antes o después del base64 (D4).
- **S10** La imagen Ubuntu 24.04 `aarch64` de Oracle trae `netfilter-persistent` y un `REJECT` en INPUT (D4).
- **S11** Docker no vacía `DOCKER-USER` al reiniciarse; el temporizador cubre el caso de que sí (D4).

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
- **R11 [Terraform retrasa el host]** → Q6: plazo de dos sesiones y vuelta al runbook manual sin rehacer nada.

## Open Questions

- **Q1 [bloqueante para `/opsx:apply`] ¿Cómo entra este change en la fila 35 y cuándo se fusiona?** `main` está
  congelado entre PR-1b y PR-2 de 35b, y el change toca `infra/`, `tools/repo-checks` y una línea de
  `cd-staging.yml`, así que no es de la clase de ADR-055 §1.
  - (a) Como **enmienda de 35b dentro de la fila 35**, fusionada en una ventana propia autorizada por el owner antes
    de 35b 6.1 (sin secretos, el push no despliega), o en la de PR-2 si 6.1 ya ocurrió.
  - (b) Fusionar junto con PR-2.
  - (c) Esperar a cerrar la fila 35 y seguir con el runbook manual.

  **Recomendación: (a).** En cualquier caso **el `apply` puede hacerse desde la rama antes de la fusión** (debate
  PO-7): la fusión no está en la ruta crítica del host. Con este change, **35b 6.3 usa la alternativa escrita**
  (`cd-staging` a mano sobre `main`), porque el plazo para relanzar la corrida del PR-1b vence el 2026-12-07 y el host
  no estará antes (debate R19).
- **Q2 [no bloqueante] ¿Cuándo entran cuotas y presupuesto?**
  - (a) Con la decisión de 35b 5.10: `governance_enabled` al decidir (sea sí o no), `payg_budget_enabled` solo si la
    decisión es pasar a pago por uso, en el mismo momento de convertir la cuenta (D1).
  - (b) Las cuotas ya en el primer `apply`.
  - (c) Todo en la consola, como la fase 1.

  **Recomendación: (a).** El primer `apply` queda mínimo y las cuotas llegan cuando la cuenta puede empezar a cobrar.
- **Q3 [no bloqueante] ¿`fmt`/`validate`/`test` en CI ya?**
  - (a) Job `terraform-static` en `ci.yml` ahora.
  - (b) Diferirlo a 35c, con el workflow reutilizable; mientras tanto, `tf.sh check` en local en cada sesión y el
    guardia de `repo-checks` en CI.

  **Recomendación: (b)** (debate PO-8): no toca `ci.yml` con `main` congelado ni choca con 35c, y quien ejecuta
  Terraform es una sola persona que ya corre `tf.sh check` antes de cada `plan`.
- **Q4 [bloqueante para el primer `apply` (tarea 3.1)] ¿Dónde vive el estado?**
  - (a) Local en la PC del owner fuera del repositorio, con copia junto a la de `.env.staging` (D6).
  - (b) Bucket de Object Storage de la misma cuenta.
  - (c) HCP Terraform.

  **Recomendación: (a).** (b) comparte el riesgo de reclamación de la cuenta.
- **Q5 [no bloqueante] ¿Hay algo creado a mano en la cuenta?** Compartimento, VCN, instancia, IP reservada, **y
  también cuotas o presupuesto** (debate R12).
  - (a) Nada: el primer `apply` crea todo.
  - (b) Sí: se importa con bloques `import` locales (anexo del README) antes del `apply`; las cuotas o el presupuesto
    hechos a mano se importan o se borran en la consola antes de encender `governance_enabled`.

  **Recomendación:** responder con lo que muestre la consola; sin respuesta, (a), y si el primer `plan` propone crear
  algo que ya existe, se detiene y se pasa a (b).
- **Q6 [bloqueante para 3.1] ¿Hasta cuándo se insiste con Terraform?** (debate PO-1)
  - (a) Plazo: **dos sesiones del owner desde 3.1**. Si al terminar la segunda no hay host creado con Terraform (por
    capacidad o por cualquier problema del código o de la cuenta), se vuelve al runbook manual **sin rehacer nada**:
    lo que Terraform haya creado (compartimento, red) sirve tal cual para el camino manual, y este change sigue en el
    tramo 2 o se aparca. La falta de capacidad A1 cuenta para el protocolo de 35b igual por los dos caminos.
  - (b) Sin plazo: Terraform hasta que salga.

  **Recomendación: (a).** El host es la ruta crítica de 35b; este change no puede retrasarlo.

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

Pendiente: ronda 2.
