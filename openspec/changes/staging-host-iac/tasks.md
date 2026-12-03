## 0. Antes de aplicar

Cada tarea cabe en menos de una hora y dice qué se ejecuta para darla por cerrada. Los **guardias** (el check de
`repo-checks`, los tests de plan, el job de CI) llevan su **falsación**: se rompe a propósito lo que vigilan, se ve el
rojo y se restaura. La documentación se verifica con un `node -e` de un solo uso que busca encabezados o frases
concretas. Para contar se usa `node`, no `grep -c` (el proxy de la shell altera la salida). Decisiones D1-D12,
supuestos S1-S6 y preguntas Q1-Q5 en `design.md`.

**La nube es del owner.** Las tareas «Owner:» las ejecuta el owner, o un agente **solo** con su confirmación
explícita en esa sesión y para esa tarea. Ningún agente ni workflow ejecuta `terraform plan` o `apply` contra la
cuenta, `oci` con escritura ni nada que cree recursos. **Repositorio público:** ninguna nota de tarea lleva IP, OCID,
región, nombre del tenancy, huellas de la cuenta ni salidas de `terraform output`; las salidas se vuelcan a ficheros
del scratchpad y se leen con `node`.

- [ ] 0.1 [infra] Las respuestas del owner a Q1-Q5 están anotadas debajo de cada pregunta del `design.md`, en una línea
  que empieza por «Respuesta del owner (AAAA-MM-DD):». Si Q1 = (c), el change se detiene acá. Si Q2, Q3 o Q4 no son
  (a), se ajustan D1, D9 o D6, la spec y estas tareas antes de seguir. Verificar: un `node -e` que cuente las líneas
  «Respuesta del owner (20» en `openspec/changes/staging-host-iac/design.md` da al menos `1` (Q1), y `5` si el owner
  contestó todas.
- [ ] 0.2 [infra] Comprobar los supuestos S1, S2, S5 y S6 en la documentación del proveedor `oracle/oci` **9.15.0**
  (registro de Terraform: `oci_core_instance` —`source_details`, `is_preserve_boot_volume_enabled`, `metadata`—, el
  bloque `provider` —`disable_auto_retries`, `retry_duration_seconds`— y `oci_limits_quota`) y anotar en cada supuesto
  del `design.md` «Comprobado (fuente: <URL>): …» o «Sin respuesta en la documentación: se comprueba en la tarea N».
  Si S1 es falso, se detiene el change y se replantea D7 antes de escribir código. Verificar: un `node -e` encuentra
  «Comprobado» o «Sin respuesta» en S1, S2, S5 y S6.

## 1. Código de Terraform (`infra/staging/terraform/`)

- [ ] 1.1 [infra] `versions.tf` (`required_version` exacto con la última 1.x estable de hoy, `oracle/oci` exacto
  `9.15.0`, `backend "local" {}` sin `path`) y `providers.tf` (`config_file_profile` y `region` por variable,
  `disable_auto_retries = true`). Generar `.terraform.lock.hcl` con
  `terraform providers lock -platform=windows_amd64 -platform=linux_amd64 -platform=linux_arm64`. Fichero de suma del
  binario de Terraform para CI: `infra/staging/terraform/.terraform-version` (versión) y
  `infra/staging/terraform/terraform.sha256` (las líneas `linux_amd64` del `SHA256SUMS` oficial de esa versión,
  comprobado contra su firma de HashiCorp). Verificar: `terraform init -backend=false` y `terraform validate` salen 0;
  un `node -e` sobre `.terraform.lock.hcl` encuentra `version = "9.15.0"` y al menos tres líneas `h1:`.
- [ ] 1.2 [infra] `variables.tf` y `terraform.tfvars.example`: `tenancy_ocid`, `region`, `config_file_profile`,
  `availability_domain_number` (1-3), `image_ocid`, `boot_volume_size_in_gbs` (50-100, por defecto 50),
  `admin_ssh_public_key` y `deploy_ssh_public_key` (validan el prefijo `ssh-ed25519 ` y rechazan `PRIVATE KEY`),
  `payg_budget_enabled` (por defecto `false`) y `budget_alert_email` (obligatorio solo si el anterior es `true`). El
  ejemplo solo lleva marcadores con `<…>`. Primero `tests/variables.tftest.hcl` con `mock_provider "oci"`,
  `command = plan` y `expect_failures`, con estos casos:
  - `rejects_boot_volume_over_100`;
  - `rejects_boot_volume_under_50`;
  - `rejects_availability_domain_4`;
  - `rejects_private_key_as_deploy_key`;
  - `rejects_non_ed25519_admin_key`;
  - `requires_alert_email_when_payg`.

  Verificar: `terraform test -filter=tests/variables.tftest.hcl` en verde; **falsación:** quitar la validación de
  `boot_volume_size_in_gbs`, ver `rejects_boot_volume_over_100` en rojo y restaurar.
- [ ] 1.3 [infra] `network.tf` (D1): VCN, Internet Gateway, tabla de rutas `0.0.0.0/0` → IGW, lista de seguridad con
  ingreso TCP 22/80/443 e ICMP tipo 3 y salida libre, `oci_core_default_security_list` sin reglas, subred pública que
  usa **solo** esa lista y esa tabla. Primero `tests/network.tftest.hcl`:
  - `security_list_opens_only_22_80_443`;
  - `default_security_list_has_no_rules`;
  - `subnet_uses_only_the_staging_security_list`.

  Verificar: `terraform test` en verde; **falsación:** añadir una regla TCP 8080, ver
  `security_list_opens_only_22_80_443` en rojo y restaurar.
- [ ] 1.4 [infra] `compute.tf` (D1, D3, D8): `data.oci_identity_availability_domains`, la instancia con forma, OCPU,
  memoria y `boot_volume_vpus_per_gb` **literales**, `source_details` desde `var.image_ocid`, `preserve_boot_volume =
  false`, `create_vnic_details { assign_public_ip = false }`, `metadata` (`ssh_authorized_keys` y `user_data`
  renderizado) y `prevent_destroy`; las fuentes de VNIC e IP privada y `oci_core_public_ip` con `lifetime =
  "RESERVED"`, `private_ip_id` y `prevent_destroy`. Primero `tests/compute.tftest.hcl`:
  - `instance_shape_is_a1_with_2_ocpu_and_12_gb`;
  - `boot_volume_uses_default_performance_and_is_not_preserved`;
  - `public_ip_is_reserved_without_ephemeral`;
  - `image_comes_from_variable_not_from_data_source`.

  Verificar: `terraform test` en verde; **falsación:** `assign_public_ip = true`, ver
  `public_ip_is_reserved_without_ephemeral` en rojo y restaurar.
- [ ] 1.5 [infra] `governance.tf` (D1, Q2): compartimento (sin `enable_delete`), `oci_limits_quota` con las sentencias
  de la fase 1.3 del runbook de despliegue (nombres según S6), y presupuesto de 1 con alertas `ACTUAL` y `FORECAST` al
  100 % con `count` sobre `payg_budget_enabled`. Primero `tests/governance.tftest.hcl`:
  - `budget_absent_without_payg`;
  - `budget_with_actual_and_forecast_alerts_when_payg`;
  - `quota_limits_a1_to_2_ocpu_and_12_gb`.

  Verificar: `terraform test` en verde; **falsación:** quitar el `count` del presupuesto, ver
  `budget_absent_without_payg` en rojo y restaurar.
- [ ] 1.6 [infra] `host-setup.sh`, pasos 1-6 de D4 (UTC, actualización, `iptables` 80/443 antes del primer `REJECT` con
  posición calculada y **un** `netfilter-persistent save`, Docker oficial, `fail2ban`, `unattended-upgrades`), con
  `set -euo pipefail`, cada paso idempotente (comprueba antes de cambiar) y una línea de registro por paso. Verificar:
  `bash -n infra/staging/terraform/host-setup.sh` sale 0; un `node -e` comprueba que la línea del `save` está antes de
  la de `docker-ce` y de la de `fail2ban` y que hay exactamente un `netfilter-persistent save`.
- [ ] 1.7 [infra] `host-setup.sh`, pasos 7-10 de D4: usuario `deploy`, `01-linkvault.conf` con `sshd -t` antes de
  reiniciar `ssh`, `/srv/linkvault-staging` y la unidad `linkvault-metadata-guard.service` (`After=`, `Requires=`,
  `PartOf=` y `WantedBy=docker.service`; `ExecStart` con `-C` antes de `-I`; sin `save`). Verificar: `bash -n` sale 0;
  con la unidad extraída a un fichero del scratchpad, `systemd-analyze verify` sale 0 si está disponible (en Windows,
  en un contenedor `ubuntu:24.04` desechable); un `node -e` encuentra las cuatro directivas de dependencia.
- [ ] 1.8 [infra] `cloud-init.yaml.tftpl` (D4: `write_files` con `host-setup.sh`, `runcmd` que lo ejecuta,
  `final_message` con `LINKVAULT-HOST-SETUP-DONE`, sin `power_state`) y `outputs.tf` (`public_ip`, `instance_id`,
  `latest_ubuntu_image_id`). Caso nuevo en `tests/compute.tftest.hcl`: `user_data_has_marker_and_no_private_key`.
  Verificar: `terraform test` en verde; el `user_data` renderizado (salida del test volcada al scratchpad, decodificada
  con `node`) pasa `cloud-init schema -c <fichero>` en un contenedor `ubuntu:24.04` desechable con `cloud-init`
  instalado.
- [ ] 1.9 [infra] `.gitignore` (patrones de D6) y `terraform fmt -recursive`. Verificar: `terraform fmt -check
  -recursive` sale 0; con un `terraform.tfstate`, un `terraform.tfvars`, un `tfplan` y un `imports.local.tf` vacíos
  creados en `infra/staging/terraform/`, `git status --porcelain` no lista ninguno; se borran.

## 2. Guardias del repositorio y CI

- [ ] 2.1 [infra] `tools/repo-checks/src/staging-terraform.check.mjs`, puntos 1-4 de D9 (tipos permitidos, forma
  literal, puertos de las listas de seguridad, `prevent_destroy` y `RESERVED`), con su target
  `check-staging-terraform` y sus `inputs` uno a uno en `tools/repo-checks/project.json`, y en el `dependsOn` del
  agregador. Verificar: `bash infra/ci/repo-checks.sh` sale 0 y el recuento sube en uno; **falsación**, cada una sobre
  la rama y restaurada: `ocpus = 4` (caso `rejects_shape_change`), un `resource "oci_core_volume"`
  (`rejects_resource_type_outside_allowlist`), una regla TCP 8080 (`rejects_extra_ingress_port`), quitar
  `prevent_destroy` de la IP (`rejects_public_ip_without_prevent_destroy`): cada una deja `repo-checks.sh` en rojo
  nombrando el fichero.
- [ ] 2.2 [infra] Puntos 5-8 de D9 (proveedor exacto y sin reintentos, backend `local` sin `path`, orden de
  `host-setup.sh`, `PRIVATE KEY`, OCID/IP en el ejemplo, ficheros prohibidos en `git ls-files` y patrones de
  `.gitignore`). El mensaje de error nunca imprime el valor que encontró. Verificar: **falsación**, cada una restaurada:
  quitar `disable_auto_retries` (`rejects_provider_auto_retries`), mover el `save` detrás de Docker
  (`rejects_save_after_docker`), `ocid1.test` en el ejemplo (`rejects_ocid_in_tfvars_example`, sin imprimirlo) y
  `git add -f` de un `terraform.tfstate` vacío (`rejects_tracked_state_file`, después `git rm --cached`).
- [ ] 2.3 [infra] Job `terraform-static` en `.github/workflows/ci.yml` (si Q3 = (a)): sin `secrets`, `permissions:
  contents: read`, descarga del zip oficial de la versión de `.terraform-version`, `sha256sum -c` contra
  `terraform.sha256`, y `fmt -check -recursive`, `init -backend=false -lockfile=readonly`, `validate` y `test`.
  Verificar: el job en verde en el PR; **falsación:** un commit temporal en la rama con un `.tf` mal indentado deja el
  job en rojo en `fmt`, y se revierte con otro commit (sin force-push).
- [ ] 2.4 [infra] `infra/staging/terraform/**` en el `paths-ignore` de `.github/workflows/cd-staging.yml`, con un
  comentario que remite a D10. Verificar: un `node -e` con el parser YAML del repositorio encuentra la entrada en
  `on.push.paths-ignore` y no encuentra `tools/**` sin sufijo `*.md`.

## 3. Comprobación de solo lectura y clave del host

- [ ] 3.1 [infra] `infra/staging/check-host.sh --phase host|stack` (por defecto `stack`, el comportamiento de hoy):
  la fase `host` ejecuta E9, P1, H1, P2-P9, H4 y H7 de D9, sin `sudo` ni escrituras. Verificar: `bash -n` sale 0;
  `bash infra/staging/check-host.sh --ip 127.0.0.1 --phase host --skip-ports` sin `--ssh` termina en una línea
  `STAGING-CHECK:` sin errores de sintaxis; el script remoto de la fase, ejecutado con `bash -s` en un contenedor
  `ubuntu:24.04` desechable, imprime todas sus claves `CLAVE=valor` (con valores de fallo) sin errores; la fase
  `stack` contra el mismo destino produce las mismas filas que antes del cambio (comparadas con `node`).
- [ ] 3.2 [infra] `.claude/commands/lv/staging-check.md`: argumento `--phase host`, que se usa tras un `apply` o una
  reconstrucción, y qué filas son regla de corte en esa fase (E9, P1, P6). Verificar: un `node -e` encuentra
  `--phase host` y las tres filas.
- [ ] 3.3 [infra] `infra/staging/host-key.sh` (D5) con un modo `--from-file <historial>` para probarlo sin la nube.
  Primero los casos, con historiales de ejemplo **sintéticos** en el scratchpad (claves generadas con `ssh-keygen` en
  el momento):
  - `fails_without_setup_marker`;
  - `fails_with_two_ed25519_lines`;
  - `fails_without_host_key_block`;
  - `prints_key_and_fingerprint_with_one_line`.

  Verificar: los cuatro casos dan la salida y el código esperados; `bash -n` sale 0; el script no contiene `sleep` en
  bucle ni reintentos (`node -e`).

## 4. Documentación

- [ ] 4.1 [infra] `infra/staging/terraform/README.md`: requisitos (Terraform fijado, CLI `oci`, `~/.oci/config`),
  `terraform.tfvars` desde el ejemplo, `init -backend-config`, `plan -out` + revisión + `apply <plan>`, la regla «un
  plan con `destroy` o `replace` de compartimento, instancia o IP se detiene», el protocolo de capacidad de D7 (con
  el `state rm` del caso `tainted`), `host-key.sh`, `--phase host`, la copia del estado, la recuperación por `import`
  y la reconstrucción por los dos caminos de D8. Verificar: un `node -e` encuentra los encabezados «Requisitos»,
  «Crear el host», «Sin capacidad», «Clave del host», «Comprobar», «Estado», «Reconstruir» y la frase de la regla.
- [ ] 4.2 [infra] `infra/README.md`, «Destino de staging real»: cada apartado que pasa a código enlaza el README de
  Terraform; «Redes de la pila y dirección de metadatos» fija la forma de 12.7 (la unidad); «Reconstrucción por
  reemplazo del volumen de arranque» describe los dos caminos. Las marcas «Pendiente (tarea)» de 35b se conservan.
  Verificar: un `node -e` encuentra `linkvault-metadata-guard`, el enlace a `infra/staging/terraform/README.md` y el
  mismo número de «Pendiente (» que antes.
- [ ] 4.3 [infra] `docs/runbooks/oracle-cloud-a1.md`: §2.4 y §4-10 remiten a «Crear el servidor con Terraform»
  (nuevo, con la clave de API de OCI); el texto manual pasa al anexo «Camino manual (sin Terraform)», marcado como no
  soportado; §6 en términos de `apply`; la lista de comprobación se ajusta. Verificar: un `node -e` encuentra el
  apartado nuevo, el anexo y «un `apply` es un intento», y no encuentra el bloque `iptables -I INPUT` fuera del anexo.
- [ ] 4.4 [infra] `docs/despliegue/RUNBOOK-DESPLIEGUE.md`: fase 1.3 (cuotas por Terraform si Q2 = (a)) y fase 2
  (crear el host con Terraform, `host-key.sh` y `/lv:staging-check --phase host`). Verificar: un `node -e` encuentra
  `--phase host` y el enlace al README de Terraform en la fase 2.
- [ ] 4.5 [infra] `openspec/changes/staging-host/tasks.md`: una línea «Cómo se cumple (staging-host-iac): …» bajo
  5.2, 5.3, 5.4, 5.5, 5.6, 5.7, 5.10, 9.1, 9.2, 9.3 y 12.7, según la tabla de D11, sin tocar sus verificaciones.
  Verificar: un `node -e` cuenta 11 líneas «Cómo se cumple (staging-host-iac)» y el `diff` de ese fichero no tiene
  líneas eliminadas.
- [ ] 4.6 [infra] `docs/adr/ADR-073.md` pasa a «Aceptado» con la fecha y la respuesta del owner, y se rellenan sus
  supuestos comprobados (0.2). Verificar: un `node -e` encuentra «Aceptado» y la fecha en el encabezado de ADR-073 y la
  línea que lo cita en ADR-051.

## 5. En la nube (owner)

- [ ] 5.1 [infra] Owner: clave de API de OCI (*My profile → API keys*), `~/.oci/config` con su perfil, directorio del
  estado fuera del repositorio (Q4) y `terraform.tfvars` desde el ejemplo, fuera del índice. Verificar: `oci iam
  availability-domain list` volcado a un fichero del scratchpad y leído con `node` da al menos 1 dominio; `git status
  --porcelain` no lista `terraform.tfvars`.
- [ ] 5.2 [infra] Owner: `terraform init -backend-config="path=<ruta de Q4>"` y el primer `terraform plan -out=tfplan`
  (sin aplicar). Si Q5 = (b), antes van los `import` locales. Verificar: `terraform show -json tfplan` volcado al
  scratchpad y leído con `node`: ninguna acción `delete` ni `replace`; los tipos ⊆ la lista de D1; ningún
  `oci_budget_*` si `payg_budget_enabled = false`; con Q5 = (b), cero `create` de lo importado.
- [ ] 5.3 [infra] Owner: `terraform apply tfplan` con el protocolo de D7 (un intento por orden; cada intento fallido
  anotado con hora, número de dominio y la línea de error, sin OCID). Cumple 35b 5.2. Verificar: lo que pide 35b 5.2
  (`uname -m`, `nproc`, `free -g`, IP con `lifetime: RESERVED`), y anotar S4 si hubo un intento fallido.
- [ ] 5.4 [infra] Owner: `infra/staging/host-key.sh` **antes del primer reinicio**, la huella en `infra/README.md` y
  la clave como `STAGING_SSH_HOST_KEY` cuando toque 35b 6.1. Cumple 35b 5.6. Verificar: lo que pide 35b 5.6
  (`known_hosts` temporal, positivo sale 0 y con otra clave `Host key verification failed`).
- [ ] 5.5 [infra] Owner, o un agente con su confirmación: `/lv:staging-check <ip> deploy --phase host`; reiniciar la
  instancia; repetirlo; ejecutar `sudo bash host-setup.sh` por SSH una segunda vez. Cumple la parte de host de 35b
  5.3-5.5. Verificar: las tres corridas terminan en `STAGING-CHECK: OK`; `sudo iptables -S INPUT` volcado antes y
  después de la segunda ejecución del script es idéntico (comparado con `node`); `sudo cat /etc/iptables/rules.v4`
  leído con `node` no contiene `DOCKER` ni `f2b-`.
- [ ] 5.6 [infra] Owner: copiar el estado junto a la copia de `.env.staging` (D6). Verificar: `node` compara el
  `sha256` del estado y de la copia: iguales.
- [ ] 5.7 [infra] Owner, solo si pasa a pago por uso (35b 5.10) y Q2 = (a): `payg_budget_enabled = true`, `plan`
  revisado y `apply` en el mismo momento de convertir la cuenta; copiar el estado otra vez. Verificar: lo que pide 35b
  5.10 (`oci budgets budget list` con importe 1) y dos reglas de alerta, `ACTUAL` y `FORECAST`, en `oci budgets
  alert-rule list` leído con `node`.

## 6. Ensayo de reconstrucción (con 35b 9.1-9.3)

Mismas condiciones que 35b 9.1: el commit y el `sha-<12>` desplegados anotados y **nada fusionado a `main`** hasta
cerrar 35b 9.4.

- [ ] 6.1 [infra] Owner: con `image_ocid` apuntando a la última imagen (`terraform output -raw
  latest_ubuntu_image_id`), `terraform plan -out=rebuild.tfplan` **sin aplicar**, para comprobar S2. Verificar:
  `terraform show -json rebuild.tfplan` leído con `node`: la acción de `oci_core_instance.staging` es `["update"]`
  (camino Terraform) o el `plan` falla por `prevent_destroy` (camino consola); anotar S2 con el resultado. Si la imagen
  es la misma que la actual, se anota y se usa el camino de consola.
- [ ] 6.2 [infra] Owner: reconstruir por el camino de 6.1 (`apply rebuild.tfplan`, o «Replace boot volume» y
  `terraform apply -refresh-only`), después 5.4 y `--phase host`. Cumple 35b 9.1-9.3 hasta la clave del host.
  Verificar: lo que pide 35b 9.1 (mismo OCID y forma, IP `RESERVED`) leído con `node`; `--phase host` en
  `STAGING-CHECK: OK` con la clave nueva; `node` compara la clave nueva con la anterior: distintas; `terraform plan`
  posterior sin cambios; anotar S3 (cloud-init se ejecutó entero: P3 en `OK`).

## 7. Cierre

- [ ] 7.1 [infra] Fila 47 de `docs/design-v0.2.md` §6 con el estado (aprobada, implementada, PR). Verificar:
  `node node_modules/@fission-ai/openspec/bin/openspec.js validate staging-host-iac --strict --no-interactive` y
  `bash infra/ci/repo-checks.sh` salen 0, y un `node -e` encuentra el número de PR en la fila 47.
