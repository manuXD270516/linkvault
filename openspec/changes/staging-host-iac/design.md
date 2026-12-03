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
| — clave de API de OCI (`~/.oci/config`) | no existía | nueva, owner (consola + CLI) |
| §4 VCN, subred, IGW, lista de seguridad (5.5, capa 1) | asistente de la consola | Terraform |
| §5 instancia A1 2/12 (5.2) | formulario de la consola | Terraform, forma fija en el código |
| §6 «Out of host capacity» | reintentos a mano | igual de a mano: un `apply` = un intento (D7) |
| §7 `iptables` 80/443 (5.5, capa 2) | SSH, en orden | cloud-init (D4) |
| §8 IP reservada, quitando la efímera | dos ediciones de la VNIC | Terraform, sin efímera (D1) |
| §9 clave del host (5.6) | historial de consola a mano | `infra/staging/host-key.sh` con la CLI de OCI (D5) |
| §9 actualizar, `unattended-upgrades`, UTC | SSH | cloud-init |
| §10 Docker oficial, `deploy`, `sshd` (5.3, 5.4) | SSH | cloud-init |
| fase 2.3 `fail2ban` (C3) | SSH | cloud-init |
| 12.7 regla `DOCKER-USER` persistente | sin forma fijada | unidad systemd en cloud-init (D4) |
| §11 pago por uso, estimador, presupuesto, cuotas (5.10, fase 1) | consola | estimador y paso a pago por uso: consola; cuotas: Terraform; presupuesto: Terraform si hay pago por uso (Q2) |
| 9.1-9.3 reconstrucción | consola + SSH | Terraform o consola + cloud-init (D8) |

Restricciones que manda el contexto:

- **Reglas de corte de costo** (`RUNBOOK-DESPLIEGUE.md`): nada fuera de Always Free; la instancia **exactamente**
  2 OCPU / 12 GB aunque la cuenta ofrezca más (regla 2); el estimador en 0 antes de pagar por uso (regla 3).
- **Repositorio público:** ni IP, ni OCID, ni nombre del tenancy, ni región elegida, ni claves en ficheros
  versionados (regla de corte 9).
- **No martillear la API de Oracle** (runbook §6.3): sin scripts de reintento automático.
- **La regla 12.7 no se guarda con `netfilter-persistent save` con Docker arriba** (`infra/README.md`): guardaría las
  cadenas que Docker regenera en cada arranque.
- **La clave del host se obtiene sin fiarse de la red** (35b D3, 5.6): nunca `ssh-keyscan` ni aceptar la primera
  conexión.
- **`main` está congelado entre PR-1b y PR-2 de 35b** (35b, tasks «Cómo leer»), salvo ventanas del owner (Q1).
- **Ningún agente ni CI toca la nube.** Todo `apply` lo lanza el owner, con el `plan` revisado.

## Goals / Non-Goals

**Goals:** que crear el host sea `terraform apply` + `host-key.sh` + `/lv:staging-check --phase host`; que
reconstruirlo sea lo mismo sin perder la instancia ni la IP; que las reglas de corte 2 y 3 las haga cumplir el
código y un guardia del repositorio, no la atención del owner; que la persistencia de 12.7 quede fijada; que el estado y
las credenciales no puedan llegar al repositorio; que nada reintente solo contra la API de Oracle.

**Non-Goals:** crear la cuenta, el MFA, el paso a pago por uso o el estimador (consola, owner); secretos de la
aplicación o del CD, `.env.staging` y su copia, la credencial del registro, el despliegue y el certificado (35b 5.7-5.9
y grupo 6); el respaldo (`staging-backups`); producción; desplegar con Terraform; un backend remoto de estado; una
matriz de regiones o proveedores; cambiar ninguna decisión de ADR-051.

## Decisions

### D1. Alcance: el host y su red, las cuotas siempre y el presupuesto solo con pago por uso

**Recursos gestionados**, y **solo estos tipos** (lista cerrada que vigila el guardia de D9):

| Recurso (`oracle/oci`) | Para qué | Por qué es gratis |
|---|---|---|
| `oci_identity_compartment` | `linkvault-staging` (runbook §2.4) | los compartimentos no se facturan |
| `oci_limits_quota` | cuotas de la fase 1: cero cómputo salvo A1, A1 ≤ 2 OCPU / 12 GB, volúmenes ≤ 200 GB | política, sin coste |
| `oci_budget_budget`, `oci_budget_alert_rule` | presupuesto de 1 en la moneda de la cuenta con alertas real y de pronóstico al 100 %; **solo** con `payg_budget_enabled = true` (Q2) | sin coste |
| `oci_core_vcn`, `oci_core_internet_gateway`, `oci_core_route_table`, `oci_core_subnet` | red con salida a Internet (runbook §4) | Always Free (VCN) |
| `oci_core_security_list` | ingreso TCP 22, 80 y 443 desde `0.0.0.0/0`; ICMP tipo 3 (PMTU); salida libre | parte de la VCN |
| `oci_core_default_security_list` | la lista por defecto de la VCN, **vacía**: no está asociada a la subred y así nadie la asocia por error con su 22 abierto | parte de la VCN |
| `oci_core_instance` | `VM.Standard.A1.Flex`, Ubuntu 24.04 `aarch64` | Always Free (A1) con la forma de abajo |
| `oci_core_public_ip` | IP pública **reservada** (`lifetime = "RESERVED"`) | regla de corte 3: el estimador la confirma en 0 antes de pagar por uso |

Las fuentes de datos (`data`) no se limitan: solo leen.

**La forma es un literal, no una variable.** `shape = "VM.Standard.A1.Flex"`, `shape_config { ocpus = 2,
memory_in_gbs = 12 }` escritos tal cual en `compute.tf`. Una variable con validación sería un mando más que alguien
puede cambiar «solo por esta vez»; un literal solo cambia con un commit que el guardia rechaza. Si un día la regla 2
cambia, cambia el guardia en el mismo commit, a la vista.

**Volumen de arranque:** `boot_volume_size_in_gbs` por variable con validación 50-100 (el runbook §5.6 dice 50-100 y
Always Free cubre 200 GB en total), `boot_volume_vpus_per_gb = 10` literal (el rendimiento equilibrado; uno mayor se
factura con pago por uso) y `preserve_boot_volume = false` (un volumen huérfano tras terminar la instancia ocuparía
cupo gratuito sin que nadie lo vea).

**IP sin efímera.** La VNIC se crea con `assign_public_ip = false` y la IP reservada se asocia a su IP privada
(`private_ip_id`, leída con `data.oci_core_vnic_attachments` + `data.oci_core_private_ips`). Desaparece el baile del
runbook §8 (quitar la efímera y asignar la reservada).

**Compartimento y cuotas siempre; presupuesto detrás de un interruptor (Q2).** Las cuotas protegen también en la cuenta
gratuita (un error de forma falla al crear, no al facturar) y no cuestan nada. El presupuesto solo tiene sentido con
pago por uso, que es decisión del owner (35b 5.10) y se hace en la consola; el runbook exige crearlo «en el mismo
momento». Con `payg_budget_enabled = true` y un `apply` inmediatamente después de convertir la cuenta se cumple. El
correo de las alertas va en `terraform.tfvars`, no versionado.

- *Descartado:* gestionar solo instancia y red, y dejar cuotas y presupuesto en la consola. Las cuotas son
  justamente la red de seguridad de la regla 2; tenerlas en código las hace revisables y reconstruibles.
- *Descartado:* el presupuesto siempre. En la cuenta gratuita no informa de nada y sería un recurso más que mantener.
- *Descartado:* NSG en vez de lista de seguridad. Para un host y tres puertos la lista basta, y es lo que ya describen
  `infra/README.md` y 35b 5.5.
- *Descartado:* dos raíces de Terraform (cuenta y host) con estados separados. Reduce el radio de un error, pero
  duplica el procedimiento del estado para un único operador y un único host; `prevent_destroy` (D8) cubre lo que
  importa.

### D2. Proveedor, versión y autenticación

- `required_providers { oci = { source = "oracle/oci", version = "9.15.0" } }`, **exacto**. Subir de versión es un
  commit con su `plan` sin cambios anotado.
- `required_version` exacto: la última 1.x estable de Terraform el día de la tarea 1.1, la misma en CI (D9).
- `.terraform.lock.hcl` **versionado**, con hashes para `windows_amd64` (la PC del owner), `linux_amd64` (CI) y
  `linux_arm64` (`terraform providers lock -platform=…`), para que `init` no acepte otro binario del proveedor.
- Autenticación: el proveedor lee `~/.oci/config` con un perfil por variable (`config_file_profile`, por defecto
  `DEFAULT`). Nada de claves ni OCID de usuario en ficheros `.tf` ni `.tfvars`. La clave de API la crea el owner en la
  consola (*My profile → API keys*) y queda en su perfil de usuario de Windows.
- **Reintentos del proveedor apagados:** `disable_auto_retries = true` en el bloque `provider`. El proveedor de OCI
  reintenta por defecto ciertos errores durante varios minutos (`retry_duration_seconds`), entre ellos los `500`,
  que es como responde «Out of host capacity». Dejarlo encendido sería exactamente el reintento automático que el
  runbook §6.3 prohíbe. El comportamiento exacto en 9.15.0 se comprueba en la documentación del proveedor antes del
  primer `apply` (supuesto S1).

### D3. La imagen se fija a propósito

La imagen de Ubuntu 24.04 `aarch64` **no** se toma de una fuente de datos «la última»: cada imagen nueva de Canonical
haría que el siguiente `plan` propusiera cambiar el origen de la instancia, que es reemplazar su disco (D8) y perder
los volúmenes de Docker. La imagen es una variable `image_ocid` en `terraform.tfvars` (los OCID de imágenes son
públicos, pero dicen la región: no se versionan). `outputs.tf` expone, solo como información, la última imagen que
devuelve `data.oci_core_images` (Canonical Ubuntu 24.04, compatible con la forma, ordenada por fecha), para que el
owner la copie cuando quiera reconstruir.

- *Descartado:* fuente de datos + `ignore_changes` sobre `source_details`. Esconde la diferencia en vez de hacerla
  deliberada, y bloquearía la reconstrucción por código de D8.

### D4. Primer arranque: cloud-init que ejecuta un único script idempotente

`cloud-init.yaml.tftpl` (con `templatefile`) solo hace tres cosas: escribir ficheros (`write_files`), ejecutar
`host-setup.sh` (`runcmd`) y dejar una marca en la consola al final (`final_message` con
`LINKVAULT-HOST-SETUP-DONE`). Todo lo demás vive en `infra/staging/terraform/host-setup.sh`, **idempotente**, que el
operador puede volver a ejecutar por SSH con `sudo` en un host ya creado (D8). Una sola fuente para el primer arranque
y para corregir un host vivo.

Contenido, **en este orden** (el orden es parte del diseño, y el guardia de D9 lo vigila):

1. Zona horaria UTC (`timedatectl set-timezone UTC`).
2. `apt-get update` y `apt-get -y full-upgrade` sin interacción (`DEBIAN_FRONTEND=noninteractive`, conservando las
   configuraciones existentes).
3. **`iptables` INPUT:** si no existen ya, insertar `ACCEPT` de TCP 80 y 443 con estado `NEW` **justo antes del primer
   `REJECT`** de la cadena (su posición se calcula, no se supone), y después `netfilter-persistent save`. Es el
   **único** `save` del script, y va **antes** de instalar Docker y `fail2ban`, que añaden cadenas propias en tiempo de
   ejecución (`DOCKER*`, `f2b-*`) que no deben quedar en `/etc/iptables/rules.v4`.
4. Docker Engine, CLI, `containerd.io` y los plugins de Buildx y Compose desde `download.docker.com` con la clave en
   `/etc/apt/keyrings/docker.asc` y `signed-by` (runbook §10, `infra/README.md` «Docker»); nunca el paquete `docker.io`.
5. `fail2ban` con la jaula `sshd` habilitada, `systemctl enable --now fail2ban`.
6. `unattended-upgrades` instalado y activado por fichero (`/etc/apt/apt.conf.d/20auto-upgrades` con
   `Update-Package-Lists "1"` y `Unattended-Upgrade "1"`), el equivalente no interactivo de
   `dpkg-reconfigure -plow unattended-upgrades`.
7. Usuario `deploy`: sin contraseña (`--disabled-password`), shell `/bin/bash`, en el grupo `docker`,
   `~deploy/.ssh/authorized_keys` (600, de `deploy`) con la clave **pública** de despliegue de la variable
   `deploy_ssh_public_key`. La de administración (`ubuntu`) entra por `metadata.ssh_authorized_keys`, como hoy.
8. `/etc/ssh/sshd_config.d/01-linkvault.conf` con `PasswordAuthentication no`, `KbdInteractiveAuthentication no`,
   `PermitRootLogin no` y `AllowUsers ubuntu deploy`. El prefijo `01-` es deliberado: en `sshd` gana el **primer** valor
   leído y los ficheros se leen en orden alfabético, así que va antes que el `50-cloud-init.conf` de la imagen. Después
   `sshd -t` y, solo si pasa, `systemctl restart ssh`.
9. `/srv/linkvault-staging` de `deploy` (35b 5.7 lo necesita antes del primer despliegue; crear el `.env.staging` sigue
   siendo de 35b).
10. **Regla 12.7** como unidad `linkvault-metadata-guard.service`:
    - `Type=oneshot`, `RemainAfterExit=yes`, `After=docker.service`, `Requires=docker.service`,
      `PartOf=docker.service` y `WantedBy=docker.service`: corre cada vez que arranca o se reinicia Docker, que es
      cuando Docker recrea su cadena `DOCKER-USER`;
    - `ExecStart` idempotente: comprueba la regla (`iptables -C DOCKER-USER -d 169.254.169.254/32 -j DROP`) y la
      inserta en la primera posición (`-I`) solo si falta;
    - **nunca** `netfilter-persistent save`. La unidad **falla** si la cadena no existe (por ejemplo, si una versión
      futura de Docker pasara a otro cortafuegos), y ese fallo se ve en `systemctl is-failed` y en la fila H8 de
      `check-host.sh`.
    - `systemctl daemon-reload && systemctl enable --now linkvault-metadata-guard.service`.

**Sin reinicio automático.** El script no reinicia: cloud-init imprime las claves del host en la consola en el primer
arranque, y el owner las captura antes de reiniciar (D5). El reinicio lo hace la verificación (tarea 5.4), que además
comprueba que todo persiste.

**Sin secretos en `user_data`.** Los metadatos de la instancia los lee cualquier proceso del host en
`169.254.169.254` y quedan en el estado de Terraform. Solo llevan claves **públicas** (las variables validan el prefijo
`ssh-ed25519 ` y rechazan `PRIVATE KEY`). Los contenedores no llegan a esa dirección por la propia regla 12.7.

- *Descartado:* todo en directivas de cloud-init (`packages`, `users`, `runcmd` sueltos). El módulo `packages` corre
  antes que `runcmd`, así que `fail2ban` arrancaría antes del `save`; y no habría forma de reaplicarlo en un host vivo.
- *Descartado:* reglas de `DOCKER-USER` en `/etc/iptables/rules.v4`. Al arrancar se cargan antes que Docker y Docker
  no garantiza conservar una cadena que crea él; además obliga a un `save` con Docker presente.
- *Descartado:* un script de configuración descargado desde GitHub en el arranque. Añade una dependencia de red y de
  un tercero al primer arranque; el script ya viaja en `user_data`.
- *Descartado:* Ansible u otra herramienta de configuración. Un host y un operador; un script idempotente con su
  verificación basta.

### D5. La clave del host, por la API del proveedor

`infra/staging/host-key.sh` (solo lectura en el host; corre en la PC del owner con la CLI `oci` y su `~/.oci/config`):

1. recibe el OCID de la instancia (de `terraform output -raw instance_id`, sin escribirlo en ningún fichero del
   repositorio);
2. captura el historial de consola (`oci compute console-history capture`), espera a que esté disponible y lo descarga
   a un temporal (`get-content`);
3. exige la marca `LINKVAULT-HOST-SETUP-DONE` (si falta, cloud-init no terminó: sale ≠0 y pide repetir más tarde, **sin
   reintentar solo**);
4. extrae la única línea `ssh-ed25519 …` entre `-----BEGIN SSH HOST KEY KEYS-----` y
   `-----END SSH HOST KEY KEYS-----`, sin comentario; si hay cero o más de una, sale ≠0;
5. imprime la clave y su huella `SHA256:` (`ssh-keygen -lf`), borra el temporal y borra la captura en OCI.

El canal es la API de OCI autenticada con la clave del owner sobre TLS: no pasa por el puerto 22 que se quiere
autenticar. La clave es el valor de `STAGING_SSH_HOST_KEY` (35b 6.1) y su huella va a `infra/README.md` («Clave del
host»), de donde la leen `/lv:staging-check` y su paso de fijado.

- *Descartado:* `oci_core_console_history` + `data.oci_core_console_history_data` en Terraform. La captura se haría en
  cada `apply` y en el momento del `apply`, antes de que cloud-init termine: la clave aún no estaría impresa.
- *Descartado:* generar la clave del host fuera e inyectarla por cloud-init (`ssh_keys`). Sobreviviría a las
  reconstrucciones, pero la **privada** viviría en `user_data`, en los metadatos de la instancia y en el estado de
  Terraform.
- *Descartado:* `ssh-keyscan` o aceptar la primera conexión. Es lo que 35b D3 prohíbe.

### D6. Estado y credenciales fuera del repositorio

- **Backend local con ruta fuera del repositorio**, por configuración parcial: `backend "local" {}` en
  `versions.tf`, y `terraform init -backend-config="path=<perfil del owner>/.linkvault/terraform/staging.tfstate"`.
  Ninguna ruta de estado se escribe en los `.tf` (Q4).
- **Qué contiene el estado:** OCID de todo, la IP reservada, la región, el `user_data` renderizado (claves públicas y
  el script) y, con pago por uso, el correo de las alertas. **No** contiene claves privadas, por D4 y D5. No es un
  secreto que dé acceso, pero sí datos que el repositorio público no debe llevar (regla de corte 9), y quien lo
  pierde pierde la correspondencia código ↔ recursos.
- **Copia:** tras cada `apply`, el owner copia `staging.tfstate` al mismo sitio fuera del host que la copia de
  `.env.staging` (35b 5.8) y compara sumas con `node`, como manda la regla de `.env.staging` de 35b.
- **Si se pierde el estado:** bloques `import { to = …, id = "<ocid>" }` en un fichero local no versionado
  (`imports.local.tf`, cubierto por `.gitignore`) con los OCID que da la consola, `terraform plan` sin cambios y
  `apply`. Nunca recrear: perdería la instancia (capacidad) y la IP (nombre y certificado).
- **`.gitignore`** suma: `**/.terraform/`, `*.tfstate`, `*.tfstate.*`, `*.tfvars` con la excepción
  `!*.tfvars.example`, `*.tfplan`, `tfplan`, `crash.log`, `crash.*.log`, `*.local.tf`, `override.tf` y
  `*_override.tf`. `.terraform.lock.hcl` **sí** se versiona.
- **`terraform.tfvars.example`** versionado, con marcadores que no parecen valores (`<ocid-del-tenancy>`,
  `<ssh-ed25519 …>`), y el guardia de D9 comprueba que ningún valor tiene forma de OCID ni de IP.
- **Credenciales:** solo `~/.oci/config` y la clave de API a la que apunta, en el perfil de Windows del owner. Esa
  clave equivale a administrar el tenancy (riesgo R2).

### D7. «Out of host capacity»: un `apply` es un intento

- El dominio de disponibilidad es la variable `availability_domain_number` (1-3, validada contra los que devuelve
  `data.oci_identity_availability_domains`). El owner la cambia a mano entre intentos.
- Con `disable_auto_retries = true` (D2), un `apply` sin capacidad **falla una vez** con el error de Oracle y termina.
  La red, el compartimento y las cuotas quedan creados (son gratuitos y el siguiente intento los reutiliza).
- **Protocolo de 35b 5.2, sin cambios:** 45 minutos por sesión, cada dominio de la región, dos rondas, anotando cada
  intento (hora, dominio y la línea de error, sin OCID) en la nota de la tarea; otro día, otra franja; tras tres días,
  el dato pasa al owner con la decisión de 5.10 (regla de corte 1). Prohibido envolver `apply` en un bucle, un
  `watch`, una tarea programada o un script de terceros de los que «cazan» capacidad.
- **Si un intento deja la instancia en el estado como `tainted`** (Oracle aceptó la creación y la terminó después), el
  siguiente `plan` pediría destruirla y `prevent_destroy` lo impide. Procedimiento: comprobar en la consola que está
  `TERMINATED`, `terraform state rm oci_core_instance.staging` y repetir. Qué hace Oracle en este caso con 9.15.0 se
  anota en el primer intento fallido (supuesto S4).

### D8. Reconstrucción: el disco se reemplaza, la instancia y la IP no

35b D14 eligió reemplazar el volumen de arranque porque conserva la instancia, su forma, su IP y **su capacidad**.
Este change lo mantiene y lo hace declarativo:

- `prevent_destroy = true` en `oci_core_instance` y en `oci_core_public_ip`. Un `plan` que destruya o reemplace
  cualquiera de los dos falla antes de tocar nada. Quitarlo es un commit deliberado.
- **Camino principal, desde Terraform:** cambiar `image_ocid` en `terraform.tfvars` a la última imagen de D3 (si es
  la misma que ya tiene la instancia, no hay diferencia que aplicar y se usa el camino de consola). Si el `plan` muestra
  `oci_core_instance.staging` como **«update in-place»** del bloque `source_details`, Oracle reemplaza el volumen de
  arranque con la instancia viva (`is_preserve_boot_volume_enabled = false`). Si el `plan` dice **«must be
  replaced»**, `prevent_destroy` lo detiene y se usa el camino de respaldo. Cuál de los dos pasa con 9.15.0 se comprueba
  en la documentación y en el `plan` real del primer ensayo (supuesto S2).
- **Camino de respaldo, consola:** «Replace boot volume» como en 35b 9.1, y después `terraform apply -refresh-only`
  para que el estado vea el volumen nuevo; el `plan` siguiente tiene que salir sin cambios.
- **En los dos caminos** el disco nuevo no tiene estado de cloud-init, así que el primer arranque vuelve a ejecutar
  `user_data` completo: 35b 9.2 y la parte de `iptables` y 12.7 de 9.3 dejan de ser pasos manuales y pasan a ser
  comprobaciones (`/lv:staging-check --phase host`). Que cloud-init se ejecute entero tras el reemplazo es el supuesto
  S3, que el ensayo comprueba.
- **Lo que cambia siempre:** la clave del host. Tras reconstruir, `host-key.sh`, actualizar `STAGING_SSH_HOST_KEY`
  (35b 9.3) y la huella de `infra/README.md`; `/lv:staging-check` se niega a conectar mientras no coincida.
- **La IP reservada sobrevive** en los dos caminos (no se toca la VNIC). Con `prevent_destroy`, ni siquiera un
  reemplazo de la instancia por error la liberaría: la reasignación a otra IP privada es una actualización en el lugar
  de `private_ip_id`.
- **Cambios de configuración en un host vivo** (por ejemplo, una línea nueva de `sshd`): se edita `host-setup.sh`, se
  ejecuta por SSH con `sudo` y se verifica con `--phase host`; el `user_data` del estado queda distinto del de la
  instancia. Si `metadata` se actualiza en el lugar con 9.15.0, el `apply` lo alinea; si fuerza reemplazo, se ignora
  `metadata["user_data"]` con `ignore_changes` y el `user_data` nuevo entra en la siguiente reconstrucción (supuesto
  S5). En ningún caso un cambio de configuración reemplaza la instancia.

- *Descartado:* `terraform apply -replace=oci_core_instance.staging` como reconstrucción. Vuelve a jugar la lotería de
  capacidad con staging caído y cambia el OCID de la instancia.
- *Descartado:* crear la instancia nueva antes de terminar la vieja. Con la cuenta gratuita no cabe (2/12 es todo el
  cupo); con pago por uso cobraría (regla de corte 2). 35b ya la dejó como variante no ensayada.

### D9. Verificación: guardia estático, CI sin credenciales y la fase `host` de `/lv:staging-check`

**Guardia en `repo-checks`:** `tools/repo-checks/src/staging-terraform.check.mjs`, target `check-staging-terraform` con
sus `inputs` explícitos (`infra/staging/terraform/*.tf`, `*.tftpl`, `host-setup.sh`, `terraform.tfvars.example`,
`.gitignore` y su propio código; ADR-048 §5) y en el `dependsOn` del agregador. Lee el HCL con expresiones acotadas,
sin el binario de Terraform, y falla nombrando el fichero si:

1. hay un `resource` de un tipo fuera de la lista de D1;
2. la instancia no tiene literalmente `shape = "VM.Standard.A1.Flex"`, `ocpus = 2`, `memory_in_gbs = 12` y
   `boot_volume_vpus_per_gb = 10`, o la validación de `boot_volume_size_in_gbs` admite más de 100;
3. una regla de ingreso de una lista de seguridad abre un puerto TCP distinto de 22, 80 o 443, un rango, UDP, o un
   protocolo que no sea TCP o ICMP tipo 3;
4. falta `prevent_destroy = true` en la instancia o en la IP, o la IP no es `RESERVED`;
5. el proveedor no está fijado exacto en `9.15.0`, falta `disable_auto_retries = true`, el backend no es `local` o
   tiene un `path` escrito;
6. en `host-setup.sh` el `netfilter-persistent save` no va antes de la instalación de Docker y de `fail2ban`, aparece
   más de un `save`, falta la unidad `linkvault-metadata-guard` con `After=docker.service`, o el fichero de `sshd` no
   se llama `01-linkvault.conf` o le falta `AllowUsers`;
7. la plantilla o el script contienen `PRIVATE KEY`, o `terraform.tfvars.example` contiene algo con forma de OCID
   (`ocid1.`) o de IPv4;
8. `git ls-files` lista algún `*.tfstate*`, `*.tfvars` (salvo `.example`), `*.tfplan` o algo bajo `.terraform/`, o el
   `.gitignore` no cubre esos patrones.

**CI (Q3):** un job `terraform-static` en `ci.yml`, sin secretos ni credenciales: instala la versión fijada de
Terraform descargando el zip oficial y comprobando su SHA-256 contra un fichero versionado (sin acciones de terceros),
y corre `terraform fmt -check -recursive`, `terraform init -backend=false -lockfile=readonly`, `terraform validate` y
`terraform test` en `infra/staging/terraform`. Ninguno habla con Oracle: los tests de `tests/*.tftest.hcl` usan
`mock_provider "oci"` y `command = plan`, así que comprueban el plan (forma, puertos, IP sin efímera, presupuesto solo
con pago por uso, validaciones de variables, `user_data` sin claves privadas) sin credenciales. El guardia estático y
los tests se solapan a propósito: el guardia mira el texto en cada `repo-checks` (también en local y en el CD), los
tests miran el plan que sale de ese texto. Solo en `ci.yml`: el CD no lo necesita (no despliega
Terraform) y así no toca el workflow reutilizable de 35c.

**Fase `host` de la comprobación de solo lectura.** Tras el `apply` todavía no hay pila, así que la mitad de
`check-host.sh` fallaría por diseño. `check-host.sh --phase host` (y `/lv:staging-check <ip> deploy --phase host`)
ejecuta, como `deploy`, con la clave del host fijada y **sin `sudo`**:

| id | Comprobación |
|---|---|
| E9 | 27017, 6379 y 8080 cerrados desde fuera (existente) |
| P1 | 80 y 443 **no filtrados** desde fuera: con nada escuchando, la conexión se rechaza (`RST`, «connection refused») en vez de agotar el plazo o volver con «no route to host» (el `REJECT` de la imagen responde con ICMP) |
| H1 | SSH solo con clave (existente) |
| P2 | `uname -m` = `aarch64`, `nproc` = 2 y `MemTotal` entre 11 y 12 GiB |
| P3 | `cloud-init status` sale 0 (terminó sin errores) |
| P4 | `docker version` (servidor), `docker compose version` y `docker buildx version` responden |
| P5 | `deploy` está en `docker` y su shell es `/bin/bash` |
| P6 | `/etc/ssh/sshd_config.d/01-linkvault.conf` es el primero del directorio y tiene las cuatro líneas |
| P7 | `fail2ban`, `unattended-upgrades` y `linkvault-metadata-guard` activos y habilitados |
| P8 | zona horaria `UTC` |
| P9 | `/srv/linkvault-staging` existe y es de `deploy` |
| H4 | fuera de loopback solo escucha 22 (existente; con la pila, 22/80/443) |
| H7 | el host llega a la dirección de metadatos (control positivo, existente) |

La regla de 12.7 desde los contenedores (H8) se comprueba en la fase completa, con la pila arriba (35b 6.4), como hoy.
La fase completa (la de siempre) no cambia y sigue siendo la que se usa tras cada despliegue.

- *Descartado:* `terraform plan` en CI. Necesita credenciales de la cuenta en GitHub, y quien tiene escritura en el
  repositorio ya tiene root en staging (ADR-051 §4); no hay motivo para darle también el tenancy.
- *Descartado:* `tflint` o `checkov`. Más herramientas que fijar; las reglas que importan aquí son las de D1-D6 y caben
  en un guardia propio que se ve fallar.

### D10. `cd-staging` no se lanza por cambios solo en `infra/staging/terraform/**`

El código de Terraform no entra en ninguna imagen ni lo copia el despliegue al host (no está en
`infra/deploy/config-files.txt`). Hoy, un push que solo lo toque lanzaría `cd-staging` y, con los secretos ya
configurados, **desplegaría** el mismo artefacto, y en mitad del ensayo de reconstrucción sería el accidente que 35b
prohíbe. Se suma `infra/staging/terraform/**` al `paths-ignore` (MODIFIED de «CD a staging omitido en fusiones solo
de documentación»). `tools/repo-checks/**` **no** se suma: es parte de `verify` y un cambio suyo sí debe correr el CD.

### D11. Qué cambia en 35b y en la documentación

35b sigue siendo el dueño de sus tareas; este change les añade **una línea** de «Cómo se cumple» y no cambia sus
verificaciones (que siguen siendo las que cierran cada tarea):

| Tarea de 35b | Se cumple con | La verificación de 35b |
|---|---|---|
| 5.2 instancia + IP | `apply` (tarea 5.2 de este change) | sin cambios (`uname`, `nproc`, `free`, IP, `lifetime: RESERVED`) |
| 5.3 Docker, 5.4 usuario, 5.5 cortafuegos | cloud-init + lista de seguridad | sin cambios, más `--phase host` |
| 5.6 clave del host | `host-key.sh` | sin cambios (`known_hosts` temporal, positivo y negativo) |
| 12.7 regla de metadatos | unidad `linkvault-metadata-guard` | sin cambios; la orden anotada en `infra/README.md` es la unidad |
| 9.1-9.3 ensayo | D8 + cloud-init | sin cambios; 9.2 y la parte de `iptables` de 9.3 pasan a ser comprobación |
| 5.7 directorio fijo | cloud-init lo crea | sin cambios (`stat`) |
| 5.10 presupuesto | `payg_budget_enabled` (si Q2 = (a)) | sin cambios (`oci budgets budget list`) |

`docs/runbooks/oracle-cloud-a1.md`: §2.4 y §4-10 se sustituyen por «Crear el servidor con Terraform» (clave de API,
`terraform.tfvars`, `init`, `plan`, `apply`, `host-key.sh`, `--phase host`), y el texto manual de esos apartados pasa
a un anexo **«Camino manual (sin Terraform)»** marcado como no soportado, que solo se usa si Terraform no está
disponible; §6 conserva el protocolo de capacidad, ahora en términos de `apply`. `infra/README.md` («Destino de
staging real») enlaza `infra/staging/terraform/README.md` en cada apartado que pasa a código, y fija la forma de 12.7.
`RUNBOOK-DESPLIEGUE.md` fase 1.3 (cuotas) y fase 2 remiten a Terraform.

### D12. Lo que no cambia

ADR-051 entero (proveedor, región de origen irreversible, 2/12, IP reservada, `sslip.io`, staging desechable); el
protocolo de capacidad; quién hace qué en la nube (el owner); la congelación de `main` entre PR-1b y PR-2; el
despliegue por `cd-staging` y `deploy.sh`; las verificaciones de 35b; `/lv:staging-check` en su fase completa.

## Supuestos a comprobar antes del primer `apply`

Comportamientos del proveedor 9.15.0 y de Oracle de los que dependen D2, D7 y D8. Se comprueban en la documentación
del proveedor (tarea 0.2) o en el primer `plan`/intento real, y el resultado se anota aquí con la fuente. Si alguno
sale distinto, se corrige la decisión antes de seguir.

- **S1** `disable_auto_retries = true` desactiva los reintentos del proveedor ante `500`/`429` (D2, D7).
- **S2** Cambiar `source_details.source_id` de `oci_core_instance` es una actualización en el lugar (reemplazo del
  volumen de arranque) y no fuerza un reemplazo de la instancia (D8).
- **S3** Tras reemplazar el volumen de arranque, cloud-init ejecuta `user_data` completo en el arranque siguiente
  (D8). Se comprueba en el ensayo (tarea 6.2).
- **S4** Qué deja en el estado un `apply` que falla por capacidad: nada, o una instancia `tainted` (D7).
- **S5** Si cambiar `metadata.user_data` es una actualización en el lugar o fuerza reemplazo (D8).
- **S6** Los nombres exactos de las cuotas (`standard-a1-core-count`, `standard-a1-memory-count`,
  `total-storage-gb`) existen en la región de origen (D1; fase 1.3 del runbook ya lo advierte).

## Risks / Trade-offs

- **R1 [Un `apply` mal revisado borra o reemplaza algo]** → `prevent_destroy` en instancia e IP; regla escrita:
  siempre `plan -out` + revisar + `apply <plan>`, y un plan con `destroy` o `replace` de compartimento, instancia o IP
  se detiene; el compartimento no se borra desde Terraform (`enable_delete` sin activar).
- **R2 [La clave de API de OCI equivale a administrar el tenancy y no pide MFA]** → vive solo en el perfil del owner,
  nunca en el repositorio, CI ni el host; se puede revocar en la consola y crear otra cuando haga falta. Un usuario de
  IAM con permisos limitados al compartimento se descarta por ahora: las cuotas y el presupuesto necesitan permisos
  sobre el tenancy y el operador es uno solo. Queda anotado en ADR-073.
- **R3 [El estado se pierde o se corrompe]** → copia junto a la de `.env.staging` tras cada `apply`, y recuperación por
  `import` sin recrear (D6).
- **R4 [Docker cambia de cortafuegos y `DOCKER-USER` deja de existir]** → la unidad de 12.7 falla en voz alta, P7 y H8
  lo detectan; se arregla antes del siguiente despliegue.
- **R5 [El orden de `host-setup.sh` se degrada en un cambio futuro]** → el guardia de D9 (punto 6) lo vigila.
- **R6 [Una actualización del sistema en el primer arranque rompe algo]** → el `full-upgrade` va antes de instalar
  nada propio y la verificación es posterior; si falla, se reconstruye.
- **R7 [`disable_auto_retries` hace fallar un `apply` por consistencia eventual de la API]** → repetir el `apply` a
  mano es seguro (idempotente) y no es «martillear»: es un intento humano más. Se anota si pasa.
- **R8 [El primer `plan` choca con recursos creados a mano]** → Q5: si existen, se importan antes; un `plan` que
  proponga crear una segunda VCN o instancia se detiene.
- **R9 [El supuesto S2 resulta falso y la reconstrucción por código no es posible]** → el camino de consola sigue
  escrito y es el que 35b ya tenía.
- **R10 [Se publica un dato de la cuenta]** → guardia del punto 7 y 8 de D9; `terraform output` se usa en la terminal y
  nunca se pega en notas públicas.

## Open Questions

- **Q1 [bloqueante para `/opsx:apply`] ¿Cómo entra este change en la fila 35 y cuándo se fusiona?** `main` está
  congelado entre PR-1b y PR-2 de 35b, y el change toca `infra/`, `tools/repo-checks`, `ci.yml` y una línea de
  `cd-staging.yml`, así que **no** es de la clase de ADR-055 §1 (sin despliegue ni `platform/*`).
  - (a) Como **enmienda de 35b dentro de la fila 35** (no es una excepción a la precedencia: es la misma fila),
    fusionada en una **ventana propia autorizada por el owner antes de 35b 6.1**. Sin secretos configurados, el push
    no despliega (termina en «verificado sin destino»), igual que PR-1b. Si 6.1 ya ocurrió, se fusiona en la ventana
    de PR-2.
  - (b) Aplicarlo desde la rama sin fusionar: el owner usa Terraform desde un `git worktree` de la rama y el change se
    fusiona junto con PR-2.
  - (c) Esperar a cerrar la fila 35 y seguir con el runbook manual.

  **Recomendación: (a).** El host todavía no existe, así que es el momento más barato: cada tarea 5.x de 35b hecha a
  mano antes de esto se rehace después. (b) deja el código del host fuera de `main` justo cuando más se usa, y la
  comprobación del CI no correría sobre lo que se aplica. (c) mantiene los tres problemas del `proposal.md`.
- **Q2 [no bloqueante] ¿Compartimento, cuotas y presupuesto en Terraform?**
  - (a) Compartimento y cuotas siempre; presupuesto y alertas detrás de `payg_budget_enabled`, que solo se enciende al
    pasar a pago por uso (D1).
  - (b) Solo host y red; compartimento, cuotas y presupuesto siguen en la consola (fase 1).
  - (c) Todo siempre, también el presupuesto en la cuenta gratuita.

  **Recomendación: (a).** Las cuotas son la red de seguridad de la regla de corte 2 y conviene que sean revisables; el
  presupuesto sin pago por uso no aporta.
- **Q3 [no bloqueante] ¿`terraform fmt` y `validate` en `ci.yml` ya?**
  - (a) Sí, job `terraform-static` en `ci.yml` (D9), solo en la integración continua.
  - (b) No: solo el guardia estático de `repo-checks` y `validate` en local; el job entra con 35c.

  **Recomendación: (a).** El repositorio es público y los runners no consumen cuota; el job no lleva secretos ni toca
  el CD, así que no interfiere con el workflow reutilizable de 35c. Con (b), un HCL roto solo se ve en la PC del owner.
- **Q4 [bloqueante para el primer `apply` (tarea 5.1), no para el debate] ¿Dónde vive el estado?**
  - (a) Local en la PC del owner, fuera del repositorio (`~/.linkvault/terraform/staging.tfstate`), con copia junto a
    la de `.env.staging` tras cada `apply` (D6).
  - (b) Un bucket de Object Storage de la misma cuenta (Always Free, 20 GB) como backend: el estado no depende de la
    PC, pero el bucket se crea antes y fuera de Terraform, y añade una credencial S3 o el backend `oci`.
  - (c) HCP Terraform (plan gratuito): estado remoto con bloqueo, pero un tercero más con cuenta y los datos de la
    cuenta fuera de Oracle.

  **Recomendación: (a).** Un solo operador y un solo host; la copia ya tiene un sitio escrito (35b 5.8). (b) mete el
  estado en la misma cuenta que puede reclamarse por inactividad.
- **Q5 [no bloqueante] ¿Hay ya algo creado a mano en la cuenta (compartimento, VCN, instancia, IP reservada)?**
  - (a) Nada: el primer `apply` crea todo.
  - (b) Sí: se importa con bloques `import` locales antes del primer `apply`, y no se recrea nada.

  **Recomendación:** responder con lo que muestre la consola; sin respuesta, se trata como (a) y el primer `plan` se
  revisa contra la consola: si propone crear algo que ya existe, se detiene y se pasa a (b).
