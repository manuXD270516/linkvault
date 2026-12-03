## 0. Antes de aplicar

Cada tarea cabe en menos de una hora y dice qué se ejecuta para darla por cerrada. Los **guardias** (el check de
`repo-checks`, los tests de plan, `plan-check.mjs`, los casos de los scripts) llevan su **falsación**: se rompe a
propósito lo que vigilan, se ve el rojo y se restaura. La documentación se verifica con un `node -e` de un solo uso que
busca encabezados o frases concretas. Para contar se usa `node`, no `grep -c`. Decisiones D1-D12, supuestos S1-S12,
riesgos R1-R12 y preguntas Q1-Q8 en `design.md`; el debate, en sus secciones «Debate ronda 1», «Debate ronda 2» y «Debate ronda 3».

**Dos tramos (D11).** **Tramo 1** (grupos 1-3): lo mínimo para crear el host, y su creación. **Tramo 2** (grupos 4-7):
con el host ya creado, el guardia del repositorio, la documentación completa, la reconstrucción y el cierre. El tramo 2
no empieza hasta cerrar 3.6, o hasta que Q6 mande volver al runbook manual.

**La nube es del owner.** Las tareas «Owner:» las ejecuta el owner, o un agente **solo** con su confirmación explícita
en esa sesión y para esa tarea. Ningún agente ni workflow ejecuta `plan` o `apply` contra la cuenta, la CLI `oci` con
escritura ni nada que cree recursos, y **ningún agente lee `~/.oci/**`**. **Cada sesión con la nube termina con 3.7**
(copia del estado y de `terraform.tfvars`, y la clave de API de la sesión borrada; la única excepción es la del
protocolo de capacidad, D2). **Repositorio público:** ninguna
nota lleva IP, OCID, región, nombre del tenancy ni salidas de `terraform output`; las salidas se vuelcan a ficheros del
scratchpad y se leen con `node`.

- [x] 0.1 [infra] Las respuestas del owner a Q1-Q8 están anotadas debajo de cada pregunta del `design.md`, en una línea
  que empieza por «Respuesta del owner (AAAA-MM-DD):». Si Q1 = (c) o Q6 = (b), se ajusta antes de seguir; si Q2, Q3 o
  Q4 no son las recomendadas, se ajustan D1, D9 o D6, la spec y estas tareas. Q8 es una sugerencia: su respuesta no
  cambia ninguna tarea. Verificar: un `node -e` que cuente las líneas «Respuesta del owner (20» en `design.md` da al
  menos `4` (Q1, Q4, Q6 y Q7, las bloqueantes).
- [x] 0.2 [infra] Comprobar S1, S2, S5, S6, S7 y S9 en la documentación del proveedor `oracle/oci` **9.15.0** y de
  Oracle, y anotar en cada supuesto «Comprobado (fuente: <URL>): …» o «Sin respuesta en la documentación: se comprueba
  en la tarea N». Si S1 es falso, se detiene el change y se replantea D7. Verificar: un `node -e` encuentra «Comprobado»
  o «Sin respuesta» en los seis.
- [ ] 0.3 [infra] Comprobación, no escritura (PO-19): la respuesta del owner a Q7, que se le pregunta aparte de la
  aprobación del change y que anota la sesión principal antes del 2026-12-07, ya figura como una línea «Primer
  despliegue (staging-host-iac Q7, AAAA-MM-DD): …» bajo la tarea 6.3 de `openspec/changes/staging-host/tasks.md` y en
  la tabla «Plazo que corre» de `docs/despliegue/RUNBOOK-DESPLIEGUE.md`, con la corrida de referencia para los 30 días
  de 9.4 y 11.6. Si falta, se detiene el change y se avisa; no se anota desde esta tarea. Verificar: un `node -e` encuentra la línea en los dos ficheros y que la fecha es anterior o igual a
  2026-12-07.

**Tramo 1: lo mínimo para crear el host.**

## 1. Código de Terraform (`infra/staging/terraform/`)

Todos los ficheros de test llevan `mock_provider "oci"` con `mock_data` por defecto para cada fuente de datos
(dominios, región de origen, imágenes, VNIC, IP privada), de modo que `terraform test` no dependa de la cuenta.

- [x] 1.1 [infra] `versions.tf` (`required_version` exacto, `oracle/oci` exacto `9.15.0`, `backend "local" {}` sin
  `path`), `providers.tf` (un solo bloque, sin `alias`, `config_file_profile` y `region` por variable,
  `disable_auto_retries = true`), `.terraform-version` y `.terraform.lock.hcl` con
  `terraform providers lock -platform=windows_amd64 -platform=linux_amd64 -platform=linux_arm64`. Verificar:
  `terraform init -backend=false` y `validate` salen 0; un `node -e` sobre el lock encuentra `version = "9.15.0"` y al
  menos tres líneas `h1:`.
  Estado (2026-12-03): hecha, con Terraform 1.17.2 (el que instaló el owner con winget; la 1.17.3 que vi en checkpoint el mismo día no estaba instalada, así que .terraform-version y required_version quedaron en 1.17.2: si el owner actualiza, se cambian los dos). versions.tf, providers.tf (un bloque, sin alias, disable_auto_retries = true, sin retries_config_file por S1; suma la variable oci_auth para la opción SecurityToken de D2/S7) y .terraform-version. terraform init -backend=false y validate salen 0; terraform providers lock con windows_amd64, linux_amd64 y linux_arm64 dio un .terraform.lock.hcl con version = "9.15.0" y 3 hashes h1:.
- [ ] 1.2 [infra] `variables.tf` y `terraform.tfvars.example` (`tenancy_ocid`, `region`, `config_file_profile`,
  `availability_domain_number` 1-3, `fault_domain` opcional, `image_ocid`, `boot_volume_size_in_gbs` 50-100,
  `admin_ssh_public_key` y `deploy_ssh_public_key` con prefijo `ssh-ed25519 ` y sin `PRIVATE KEY`,
  `governance_enabled` y `payg_budget_enabled` en `false`, `budget_alert_email` obligatorio solo con pago por uso). El
  ejemplo solo con marcadores `<…>`. Primero `tests/variables.tftest.hcl` con `expect_failures`:
  `rejects_boot_volume_over_100`, `rejects_boot_volume_under_50`, `rejects_availability_domain_4`,
  `rejects_private_key_as_deploy_key`, `rejects_non_ed25519_admin_key`, `requires_alert_email_when_payg`. Verificar:
  `terraform test` en verde; **falsación:** quitar la validación del volumen, ver `rejects_boot_volume_over_100` en rojo
  y restaurar.
  Estado (2026-12-03): código listo; falta verificar con Terraform (no instalado). Escritos variables.tf, terraform.tfvars.example (solo marcadores) y tests/variables.tftest.hcl con los seis casos pedidos más accepts_valid_variables, rejects_deploy_key_with_comment y accepts_alert_email_when_payg. Pendiente: terraform test en verde y la falsación (quitar la validación del volumen, ver rejects_boot_volume_over_100 en rojo, restaurar).
- [ ] 1.3 [infra] `network.tf` (D1): compartimento, VCN, IGW, tabla de rutas, lista de seguridad (TCP 22/80/443, ICMP
  3, salida libre), lista por defecto sin reglas, subred que usa solo esas. Primero `tests/network.tftest.hcl`:
  `security_list_opens_only_22_80_443`, `default_security_list_has_no_rules`,
  `subnet_uses_only_the_staging_security_list`. Verificar: `terraform test` en verde; **falsación:** una regla TCP
  8080 deja `security_list_opens_only_22_80_443` en rojo; restaurar.
  Estado (2026-12-03): código listo; falta verificar con Terraform (no instalado). network.tf y tests/network.tftest.hcl con security_list_opens_only_22_80_443, default_security_list_has_no_rules y subnet_uses_only_the_staging_security_list. Riesgo anotado: la comparación de la subred contra el id de la lista puede ser desconocida en un plan con proveedor simulado (hoy solo se afirma length == 1). Pendiente: terraform test y la falsación (regla TCP 8080 deja el primer caso en rojo).
- [ ] 1.4 [infra] `compute.tf` (D1, D3, D8): instancia con forma, OCPU, memoria y `boot_volume_vpus_per_gb`
  literales, `source_details` desde `var.image_ocid` con `is_preserve_boot_volume_enabled = false`,
  `preserve_boot_volume = false`, `fault_domain` opcional, VNIC sin IP pública, `precondition` de región de origen,
  `depends_on` sobre la cuota y `prevent_destroy`; IP `RESERVED` con `private_ip_id` y `prevent_destroy`. Primero
  `tests/compute.tftest.hcl`: `instance_shape_is_a1_with_2_ocpu_and_12_gb`,
  `boot_volume_is_never_preserved`, `public_ip_is_reserved_without_ephemeral`,
  `image_comes_from_variable_not_from_data_source`, `rejects_region_other_than_home` (`expect_failures` sobre la
  precondición). Verificar: `terraform test` en verde; **falsación:** `assign_public_ip = true` deja
  `public_ip_is_reserved_without_ephemeral` en rojo; restaurar.
  Estado (2026-12-03): código listo; falta verificar con Terraform (no instalado). compute.tf (forma, volumen, VNIC sin IP pública, precondición de región de origen, depends_on de la cuota, prevent_destroy, IP RESERVED) y tests/compute.tftest.hcl con los cinco casos pedidos (más los de 1.6 en el mismo fichero). Por S5 (0.2): la instancia lleva lifecycle ignore_changes = [metadata[user_data], metadata[ssh_authorized_keys]]; terraform test no ve lifecycle, así que lo debe vigilar el guardia del repositorio (propuesta para 4.2/4.3: texto de ignore_changes y prevent_destroy en la instancia y la IP) y plan-check ya ve cualquier replace. Supuesto sin comprobar: nombres de atributos del esquema (boot_volume_vpus_per_gb e is_preserve_boot_volume_enabled en source_details, preserve_boot_volume en la raíz). Pendiente: terraform test y la falsación (assign_public_ip = true deja public_ip_is_reserved_without_ephemeral en rojo).
- [ ] 1.5 [infra] `governance.tf` (D1, Q2): `oci_limits_quota` con `count` sobre `governance_enabled` (nombres según
  S6) y presupuesto de 1 con alertas `ACTUAL` y `FORECAST` al 100 % con `count` sobre los dos interruptores. Primero
  `tests/governance.tftest.hcl`: `no_governance_by_default`, `quota_without_budget_when_governance_only`,
  `budget_with_actual_and_forecast_alerts_when_payg`, `quota_limits_a1_to_2_ocpu_and_12_gb`. Verificar:
  `terraform test` en verde; **falsación:** quitar el `count` del presupuesto deja `no_governance_by_default` en rojo;
  restaurar.
  Estado (2026-12-03): código listo; falta verificar con Terraform (no instalado). governance.tf con oci_limits_quota (count sobre governance_enabled) y presupuesto de 1 con alertas ACTUAL y FORECAST al 100 % (count sobre los dos interruptores). Por S6 (0.2): las sentencias fijan 2 OCPU, 12 GB y 200 GB en el dominio elegido (where request.ad = ...) y Zero en el resto (where request.ad != ...); el caso quota_limits_a1_to_2_ocpu_and_12_gb comprueba las seis sentencias. Tests en tests/governance.tftest.hcl. Pendiente: terraform test y la falsación (quitar el count del presupuesto deja no_governance_by_default en rojo).
- [ ] 1.6 [infra] `cloud-init.yaml.tftpl` (D4: `write_files` del script con `encoding: b64` y `filebase64`,
  `/etc/linkvault/host-setup.env` con las claves públicas, `runcmd` que ejecuta el script; sin `power_state`) y
  `outputs.tf` (`public_ip`, `instance_id`, `latest_ubuntu_image_id`). Caso nuevo en `tests/compute.tftest.hcl`:
  `user_data_carries_script_in_base64_and_no_private_key`. Verificar: `terraform test` en verde; el `user_data`
  renderizado, decodificado con `node` en el scratchpad, pasa `cloud-init schema -c <fichero>` en un contenedor
  `ubuntu:24.04` desechable, y su tamaño queda por debajo de 30 KB.
  Estado (2026-12-03): código listo; verificado en parte; falta verificar con Terraform (no instalado). cloud-init.yaml.tftpl y outputs.tf escritos; el caso user_data_carries_script_in_base64_and_no_private_key y metadata_fits_in_32000_bytes están en tests/compute.tftest.hcl. Verificado sin Terraform: renderizada la plantilla con node (mismo reemplazo simple de ${...}), cloud-init schema -c en un contenedor ubuntu:24.04 da «Valid schema» y un YAML roto da rojo; por S9 (0.2) el metadata completo codificado (user_data en base64 + clave de admin + nombres de claves) mide 26 575 bytes frente a 32 000 (margen de unos 5 KB: el script solo puede crecer unos 3 KB antes de acercarse al límite). Pendiente: terraform test y que el user_data decodificado del plan pase el esquema.
- [ ] 1.7 [infra] `.gitignore` (patrones de D6) y `terraform fmt -recursive`. Verificar: `fmt -check -recursive` sale
  0; con `terraform.tfstate`, `terraform.tfvars`, `tfplan` e `imports.local.tf` vacíos creados en el directorio,
  `git status --porcelain` no lista ninguno; se borran.
  Estado (2026-12-03): código listo; verificado en parte; falta verificar con Terraform (no instalado) el fmt -check -recursive. .gitignore en infra/staging/terraform/ con los patrones de D6. Verificado: con terraform.tfstate, terraform.tfstate.backup, terraform.tfvars, tfplan, staging.tfplan, imports.local.tf y .terraform/ vacíos creados en el directorio, git status --porcelain --untracked-files=all no lista ninguno (y terraform.tfvars.example sí aparece); falsado quitando el patrón *.tfstate (aparece el fichero) y restaurado; los ficheros de prueba se borraron.

## 2. Scripts, comprobación y README mínimo

- [x] 2.1 [infra] `host-setup.sh`, función `main` y pasos 1-6 de D4: `set -Eeuo pipefail`, `STEP` asignado antes de cada paso (C4), `DPkg::Lock::Timeout=600`,
  lectura de `host-setup.env` línea a línea sin `source` (N8), UTC, actualización, `iptables` con las dos ramas (sin
  cadenas `DOCKER*` ni `f2b-*` en `iptables-save`: `save`; con ellas: edición de `rules.v4` validada con
  `iptables-restore --test` e `-I` en vivo; N9), fallo si INPUT no tiene `REJECT`, Docker oficial, `fail2ban`,
  `unattended-upgrades`. Verificar: `bash -n` sale 0; en un contenedor `ubuntu:24.04` desechable con `iptables`:
  la función de cortafuegos sobre un `rules.v4` sin las reglas las añade antes del `REJECT`, aplicada dos veces deja
  el fichero igual (`node` compara), con un `rules.v4` sin `REJECT` sale ≠0 (`fails_without_reject`) y con una
  cadena `f2b-sshd` cargada no llama a `save` (`no_save_with_foreign_chains`, con un `netfilter-persistent` falso
  que registra la llamada); un `host-setup.env` con `DEPLOY_SSH_PUBLIC_KEY=$(touch /tmp/x)` se rechaza sin crear
  `/tmp/x` (`rejects_malformed_env_line`).
  Estado (2026-12-03): hecha. Casos en infra/staging/terraform/script-tests/host-setup.container-test.sh (contenedor ubuntu:24.04 con NET_ADMIN, lanzados por host-setup.test.sh): firewall_adds_rules_before_reject, firewall_is_idempotent, firewall_edits_file_with_foreign_chains, no_save_with_foreign_chains, fails_without_reject, rejects_malformed_env_line y accepts_valid_env_line, y bash -n. Rojo inicial con el script ausente; falsados (regex de cadenas ajenas, comprobación de REJECT, validación del env, idempotencia -C) y restaurados.
- [x] 2.2 [infra] `host-setup.sh`, pasos 7-11 de D4 y lo transversal: autoinstalación en
  `/usr/local/sbin/linkvault-host-setup.sh` (N1), `trap … ERR` con `LINKVAULT-HOST-SETUP-FAILED step=<n>` (N7),
  `deploy`, `01-linkvault.conf` con `sshd -t` antes de reiniciar, `/srv/linkvault-staging`, las dos unidades
  (`linkvault-metadata-guard.service` con `RemainAfterExit=yes`; `linkvault-metadata-guard-recheck.service` con
  `Requisite=docker.service`) y el `.timer` de 5 min que dispara la segunda (N5), y la marca
  `LINKVAULT-HOST-SETUP-OK sha256=…` como última acción de `main`. Verificar: `bash -n` sale 0; `systemd-analyze
  verify` de las dos unidades y del temporizador sale 0 en un contenedor desechable, y el temporizador apunta a la de
  `-recheck` (`node`); con `/dev/console` redirigido a un fichero, ejecutado desde otra ruta el script deja una copia
  idéntica en la ruta fija (`installs_itself`), y, **ejecutado de verdad en un contenedor `ubuntu:24.04`
  desechable** con un paso que falla a propósito (por ejemplo, el de `sshd` con un fichero inválido), deja
  `LINKVAULT-HOST-SETUP-FAILED step=<n>` con el número de ese paso y no la `OK` (`writes_failed_marker_on_error`, C4); un `node -e` comprueba que no hay `reload` ni `restart` de
  `netfilter-persistent`.
  Estado (2026-12-03): hecha. Casos en script-tests/host-setup.container-test.sh: units_verify (systemd-analyze verify de las dos unidades y el temporizador; el temporizador apunta a -recheck), installs_itself, writes_ok_marker_last, writes_failed_marker_on_error (ejecutado de verdad: sshd -t con un fichero inválido da FAILED step=8 y no la OK), writes_failed_marker_on_set_e_failure (trap ERR heredado, step=2) y no_reload_restart_of_netfilter_persistent. Falsados y restaurados: sin trap, sin -E, sin sshd -t, sin autoinstalación, con reload, temporizador a la unidad equivocada.
- [x] 2.3 [infra] `tf.sh` (D6): `check`, `plan` (corre `check` antes y se niega si falla; siempre `-out`),
  `plan --refresh-only` y `apply` (solo de un plan que pasó `plan-check.mjs`); `plan`/`apply` se niegan si la ruta
  del estado, normalizada con `cygpath -m`, está dentro de cualquier work tree de git o sin configurar, o si la
  versión de `terraform` no es la de `.terraform-version`; sin reintentos. Casos: `refuses_state_inside_repo_windows_path`
  (`C:\…`), `refuses_state_inside_repo_msys_path` (`/c/…`), `refuses_state_inside_main_checkout`,
  `refuses_unconfigured_state`, `refuses_wrong_terraform_version`, `plan_refuses_when_check_fails`,
  `refresh_only_plan_goes_through_plan_check`, `check_runs_fmt_validate_test`. Verificar: los ocho casos dan el
  código esperado (con un `terraform` falso en el `PATH` que registra los argumentos); `bash -n` sale 0.
  Estado (2026-12-03): hecha. script-tests/tf.test.sh con un terraform falso en el PATH: los ocho casos pedidos (refuses_state_inside_repo_windows_path, _msys_path, _main_checkout, refuses_unconfigured_state, refuses_wrong_terraform_version, plan_refuses_when_check_fails, refresh_only_plan_goes_through_plan_check, check_runs_fmt_validate_test) más positivo y cinco de apply (sin plan comprobado, opciones distintas, plan modificado, plan-check en rojo). Rojo inicial sin tf.sh; falsados y restaurados: sin la guardia de work tree, sin cygpath, sin la versión, sin check antes del plan, sin --refresh-only a plan-check. Nota: el estado se configura con LV_TF_STATE y el plan queda al lado (<estado>.tfplan).
- [x] 2.4 [infra] `plan-check.mjs` (D9) con `--rebuild` y `--allow-delete <dirección>`, sin imprimir valores. Casos con
  planes JSON sintéticos en el scratchpad: `rejects_delete`, `rejects_replace`,
  `rejects_source_details_change_without_rebuild`, `allows_source_details_change_with_rebuild`,
  `rejects_resource_type_outside_allowlist`, `rejects_shape_change` (`ocpus` 4 en el valor planificado),
  `rejects_second_instance`, `rejects_auto_retries_enabled` (C1),
  `accepts_refresh_only_with_source_drift` (plan `--refresh-only` con deriva de `source_details` y sin acciones; C2),
  `allows_delete_of_governance_resource_with_flag`,
  `rejects_allow_delete_outside_governance` (`--allow-delete oci_core_instance.staging`),
  `accepts_create_only_plan`. Verificar: los doce casos dan el código esperado y ninguna salida contiene un valor del
  plan (`node` busca los valores sintéticos en la salida).
  Estado (2026-12-03): hecha. script-tests/plan-check.test.mjs con 27 casos sobre planes JSON sintéticos: los doce pedidos (rejects_delete, rejects_replace, rejects_source_details_change_without_rebuild, allows_source_details_change_with_rebuild, rejects_resource_type_outside_allowlist, rejects_shape_change, rejects_second_instance, rejects_auto_retries_enabled, accepts_refresh_only_with_source_drift, allows_delete_of_governance_resource_with_flag, rejects_allow_delete_outside_governance, accepts_create_only_plan) y quince más (vpus, volumen conservado, retries_config_file por S1, etc.); ninguna salida contiene el valor centinela de los planes. Rojo inicial sin el script (27 fallos); falsadas nueve reglas y restauradas. Supuestos de forma del JSON a confirmar con el primer plan real (3.2): boot_volume_vpus_per_gb e is_preserve_boot_volume_enabled dentro de source_details, preserve_boot_volume en la raíz de la instancia; en un plan --refresh-only la instancia puede faltar en planned_values (se admite).
- [x] 2.5 [infra] `host-key.sh` (D5) con `--from-file` (por defecto) e `--instance` (opcional, CLI). Casos con
  historiales sintéticos (claves generadas en el momento con `ssh-keygen`): `fails_without_setup_marker`,
  `fails_with_setup_error` (marca `LINKVAULT-HOST-SETUP-FAILED`), `fails_with_failed_marker_after_ok` (una ejecución
  posterior fallida pesa más que una marca de éxito anterior), `fails_with_two_ed25519_lines`, `fails_without_host_key_block`,
  `prints_key_and_fingerprint_with_one_line`. Verificar: los seis casos dan la salida y el código esperados; el script
  no tiene bucles de espera ni reintentos (`node -e`).
  Estado (2026-12-03): hecha. infra/staging/host-key.sh y script-tests/host-key.test.sh (claves generadas con ssh-keygen en el momento, historiales con CRLF): los seis casos pedidos más fails_with_cloud_init_error_after_ok, accepts_ok_after_an_earlier_failed_run (gana la última marca), usos incorrectos y has_no_wait_loops_or_retries (node). Rojo inicial sin el script; falsados (última marca, dos claves, sin OK, un sleep) y restaurados. --instance quedó implementado pero sin probar contra la CLI (prohibida); solo se prueba la validación del OCID.
- [ ] 2.6 [infra] `check-host.sh --phase host|stack` (por defecto `stack`), parte de fuera: E9 y P1 clasificada por el
  error del sistema con `timeout 6 bash -c 'exec 3<>/dev/tcp/<ip>/<p>' 2>&1` («Connection refused» = OK; «No route to
  host» o plazo = FALLO), `nc -vz -w5` como alternativa y `curl` solo como respaldo (C3). Verificar los tres casos
  —rechazo (`p1_ok_on_refused`), `REJECT --reject-with icmp-host-prohibited` (`p1_fails_on_icmp_reject`) y plazo
  agotado (`p1_fails_on_timeout`)— **desde Windows (Git Bash) y desde un contenedor Linux**, contra un contenedor
  desechable con nada escuchando en 80, con esa regla `REJECT` en 80, y contra `192.0.2.1`. Si en alguna plataforma no
  se distingue el `REJECT` del rechazo, P1 pasa a `INFO` en esa plataforma y se anota. La fase `stack`
  produce las mismas filas que antes del cambio (`node` compara).
  Estado (2026-12-03): código listo y verificado en parte; no marcada. script-tests/check-host-phase.test.sh: desde un contenedor Linux los tres casos (p1_ok_on_refused, p1_fails_on_icmp_reject con REJECT --reject-with icmp-host-prohibited, p1_fails_on_timeout contra 192.0.2.1) dan lo esperado; desde Windows (Git Bash) dan lo esperado el rechazo (127.0.0.1) y el plazo (192.0.2.1). PENDIENTE: el caso REJECT con ICMP desde Windows no se pudo reproducir (un contenedor de Docker Desktop no es alcanzable por IP desde Windows y el puerto publicado pasa por un proxy que acepta la conexión); queda por comprobar contra el host real en 3.5 y, si Windows no distingue el REJECT del rechazo, decidir que P1 pase a INFO en esa plataforma (decisión de la sesión principal). La fase stack da las mismas filas que antes (stack_phase_rows_unchanged, comparada con ee0341c4). Falsados y restaurados: filtered como OK, ICMP tratado como rechazo, una fila E1 renombrada.
- [x] 2.7 [infra] `check-host.sh --phase host`, parte por SSH: H1, P2-P10 (P3 con `cloud-init status --format json`,
  P6 textual, P7 con las dos unidades y el temporizador de N5, P10 con `--setup-sha` o, sin él, el sha del
  `host-setup.sh` del árbol de trabajo), H4 y H7, sin `sudo` ni escrituras; marca de regla de corte en E9, P1, P3, P6 y
  P7. Verificar: `bash -n` sale 0; el script remoto ejecutado con `bash -s` en un contenedor `ubuntu:24.04`
  desechable imprime todas sus claves `CLAVE=valor` sin errores de sintaxis.
  Estado (2026-12-03): hecha. check-host.sh --phase host por SSH (H1, P2-P10, H4, H7; sin sudo ni escrituras; regla de corte marcada en E9, P1, P3, P6 y P7) y --setup-sha. script-tests/check-host-remote.test.sh (contenedor ubuntu:24.04): el script remoto con bash -s imprime las 27 claves sin errores de sintaxis, no usa sudo, y con un ssh falso se ven las filas y las marcas; P10 falla con otro sha y da OK con el instalado o, sin --setup-sha, con el host-setup.sh del árbol. Falsados y restaurados: clave renombrada, sin marca de corte en P3, un sudo. Limitación: en el contenedor no hay systemd ni cloud-init, así que la verificación es de forma, no de valores (los valores se ven en 3.5).
- [x] 2.8 [infra] `infra/staging/terraform/README.md` mínimo: «Si algo sale raro» (primero: sin `destroy`, mirar la
  consola, volver al runbook manual solo por los problemas de Q6), requisitos, clave de API por sesión (crear, usar,
  borrar; la excepción de hasta 3 días durante el protocolo de capacidad y solo con la cuenta gratuita;
  `SecurityToken` como opción que exige instalar la CLI; «los agentes no leen `~/.oci/**`» y la sugerencia al owner
  de Q8), `tf.sh check|plan|apply`, «Sin capacidad» (protocolo y cómo distinguir `LimitExceeded`/`QuotaExceeded` y
  `409`), clave del host, `--phase host`, copia del estado, rotación de la clave de `deploy` (N8) y la regla de
  fusión hasta 35c (`tf.sh check` citado en el PR, N12). Verificar: un `node -e` encuentra esos encabezados, la frase
  «no leen `~/.oci/**`», «3 días» y «tf.sh check» en la regla de fusión.
  Estado (2026-12-03): hecha. infra/staging/terraform/README.md mínimo; un node -e (chk de encabezados y frases) encuentra «Si algo sale raro», requisitos, clave de API por sesión, tf.sh check|plan|apply, «Sin capacidad», clave del host, --phase host, copia del estado, rotación de la clave de deploy, la regla de fusión con «tf.sh check», «no leen `~/.oci/**`» y «3 días», y no hay OCID ni IP; con el README ausente el chequeo falla. Quedan para 5.1 el anexo y «Reconstruir».
- [x] 2.9 [infra] `docs/runbooks/oracle-cloud-a1.md`: apartado nuevo «Crear el servidor con Terraform» (camino
  preferido) que remite al README; §2.4 y §4-10 **siguen vigentes** como camino alternativo, con una línea que lo dice,
  y una nota en §4 y §7: si Terraform ya creó la red, el camino manual usa **su** VCN y **su** lista
  `linkvault-staging`, no la por defecto, y un host creado a mano se importa antes del tramo 2 (anexo del README; N10).
  `.claude/commands/lv/staging-check.md`: `--phase host`, `--setup-sha` y las reglas de corte de esa fase. Verificar:
  un `node -e` encuentra el apartado nuevo, la línea de «camino alternativo», la nota en §4 y en §7 y `--phase host` en
  el comando, y no
  encuentra «no soportado» en el runbook.
  Estado (2026-12-03): hecha. Runbook: apartado «Crear el servidor con Terraform (camino preferido)», línea de camino alternativo (§2.4 y §4-10 siguen vigentes), notas en §4 y §7 sobre la VCN y la lista linkvault-staging de Terraform y el import de un host manual; staging-check.md con --phase host, --setup-sha y las reglas de corte. Un node -e los encuentra y no hay «no soportado» (falsado añadiendo la frase: rojo; restaurado).

## 3. En la nube (owner)

- [ ] 3.1 [infra] Owner: clave de API de la sesión (consola con MFA), `~/.oci/config` con su perfil; clave de
  despliegue con `ssh-keygen -t ed25519 -N ""` fuera del repositorio, su pública en `terraform.tfvars` y su huella en
  `infra/README.md` («Usuario de despliegue»); directorio del estado fuera del repositorio (Q4); `terraform.tfvars`
  desde el ejemplo. Abre el plazo de Q6. Verificar: `tf.sh check` sale 0; `tf.sh plan` sale 0 y su salida volcada al
  scratchpad, leída con `node`, muestra que leyó los dominios de disponibilidad (fuente de datos sin error);
  `git status --porcelain` no lista `terraform.tfvars`.
- [ ] 3.2 [infra] Owner: primer `tf.sh plan` revisado (si Q5 = (b), antes los `import` locales del anexo). Verificar:
  `plan-check.mjs` en verde; `terraform show -json` leído con `node`: solo `create`, ningún recurso de `governance.tf`,
  y con Q5 = (b) ningún `create` de lo importado.
- [ ] 3.3 [infra] Owner: sesión 1 de creación (45 minutos como máximo): `tf.sh apply` con el protocolo de D7, un
  intento por orden, cada intento fallido anotado en la nota acumulada (hora, número de dominio, línea de error sin
  OCID) y, tras cada fallo, *Block Storage → Boot Volumes* revisado sin huérfanos. Verificar: si hay instancia, lo que
  pide 35b 5.2 (`uname -m`, `nproc`, `free -g`, IP con `lifetime: RESERVED` vista en la consola); si no, la nota con
  los intentos y S4 anotado.
- [ ] 3.4 [infra] Owner: cada sesión siguiente, solo si la anterior no dio instancia, igual que 3.3 y en otra franja,
  **hasta agotar el protocolo de 35b 5.2** (tres días; agotarlo es la regla de corte 1, no Q6). La falta de capacidad
  no consume el plazo de Q6; **solo** lo consumen las sesiones con un problema de código, herramienta o cuenta (S1
  falso, `tf.sh check`/`plan` que no pasa, autenticación que falla, `plan-check.mjs` en rojo sin causa clara), y a la
  segunda de esas se vuelve al runbook manual sin rehacer lo creado (PO-13). Verificar: lo mismo que 3.3; la nota
  acumulada clasifica cada sesión como «capacidad» o «problema de Q6» y, si aplica, anota la decisión de Q6.
- [ ] 3.5 [infra] Owner: **antes del primer reinicio**, historial de consola copiado de la web a un fichero fuera del
  repositorio y `host-key.sh --from-file`; la huella a `infra/README.md`; `known_hosts` temporal; `--phase host`
  (P10 contra el `host-setup.sh` del árbol de trabajo); `sudo sshd -T` por SSH como `ubuntu`. Cumple 35b 5.6 y la parte de
  host de 5.3-5.5. Verificar: lo que pide 35b 5.6 (positivo sale 0, con otra clave `Host key verification failed`);
  `STAGING-CHECK: OK`; `sshd -T` volcado y leído con `node`: `passwordauthentication no`,
  `kbdinteractiveauthentication no`, `permitrootlogin no`, `allowusers ubuntu deploy`.
- [ ] 3.6 [infra] Owner, o un agente con su confirmación: reiniciar la instancia; `--phase host`; copiar
  `host-setup.sh` con `scp -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<tmp>` y ejecutarlo con `sudo bash`;
  `--phase host` otra vez. Verificar: las dos corridas en `STAGING-CHECK: OK`; `sudo iptables -S INPUT`
  antes y después de la segunda ejecución, idéntico (`node`); `sudo cat /etc/iptables/rules.v4` sin `DOCKER` ni
  `f2b-` (`node`).
- [ ] 3.7 [infra] Owner, al final de **cada** sesión (3.1-3.6, 3.8, 6.x): copiar `staging.tfstate` y
  `terraform.tfvars` junto a la copia de `.env.staging`; borrar la clave de API de la sesión en la consola y su
  fichero. **Excepción (PO-14):** durante el protocolo de capacidad (3.3-3.4) y solo con la cuenta gratuita, la clave
  puede quedar entre sesiones hasta 3 días desde que se creó; se borra sí o sí al crearse el host, al agotarse el
  protocolo o antes de pasar a pago por uso. Verificar: `node` compara los `sha256` de los dos ficheros con sus copias: iguales; en la consola, *API
  keys* no muestra ninguna clave activa, o, bajo la excepción, una sola con su fecha de creación de hace menos de 3
  días (anotado en la nota de la sesión).
- [ ] 3.8 [infra] Owner, al tomar la decisión de 35b 5.10: **antes** de pasar a pago por uso, comprobar que no queda
  ninguna clave de API activa; después, con una clave de sesión nueva, `governance_enabled = true` (y
  `payg_budget_enabled = true` si la decisión es sí), `tf.sh plan`/`apply` en el mismo momento de convertir la cuenta,
  y 3.7. Verificar: lo que pide 35b 5.10; *Quota Policies* muestra la política; con pago por uso, dos reglas de alerta
  (`ACTUAL` y `FORECAST`) en el presupuesto, vistas en la consola.

**Tramo 2: con el host creado.**

## 4. Guardia del repositorio y `paths-ignore`

- [ ] 4.1 [infra] `tools/repo-checks/src/staging-terraform.check.mjs`, puntos 1-2 de D9 (ficheros prohibidos en
  `git ls-files` y `.gitignore`; `PRIVATE KEY`; OCID o IPv4 en el ejemplo, sin imprimir el valor), target
  `check-staging-terraform` con **`cache: false`** y en el `dependsOn` del agregador. Verificar: `repo-checks.sh` sale
  0 y el recuento sube en uno; **falsación, sin `--skip-nx-cache`:** `git add -f` de un `terraform.tfstate` vacío
  (`rejects_tracked_state_file`) y `ocid1.test` en el ejemplo (`rejects_ocid_in_tfvars_example`) dejan `repo-checks.sh`
  en rojo; restaurar con `git rm --cached` y deshaciendo la edición.
- [ ] 4.2 [infra] **Opcional y diferible** (PO-18): puntos 3-4 de D9 (forma literal; `module`, `count`/`for_each`/`dynamic` en la instancia, más de una
  instancia, `alias`, más de un `provider`), comparando sin comentarios. Verificar: **falsación**, cada una restaurada:
  `ocpus = 4` (`rejects_shape_change`), `ocpus = 4` con una línea comentada `# ocpus = 2`
  encima (`ignores_comments`), `count = 1` en la instancia (`rejects_count_on_instance`), un segundo `provider "oci"` con
  `alias` (`rejects_provider_alias`).
- [ ] 4.3 [infra] Puntos 5-8 de D9 (orden dentro de `main`, `save` condicionado y único, sin `reload`/`restart`, marca
  al final; `filebase64` y sin `%{`; sin `\r`; tamaño < 30 KB). Verificar: **falsación**, cada una restaurada: mover el
  paso de `iptables` detrás de Docker (`rejects_firewall_after_docker`), `templatefile` sobre el script
  (`rejects_templated_script`), un `\r` en `host-setup.sh` (`rejects_carriage_return`).
- [ ] 4.4 [infra] `infra/staging/terraform/**` en el `paths-ignore` de `cd-staging.yml`, con un comentario que remite a
  D10. Verificar: un `node -e` con el parser YAML del repositorio encuentra la entrada en `on.push.paths-ignore`.

## 5. Documentación

- [ ] 5.1 [infra] README de Terraform completo: anexo de recuperación (`import` tras perder el estado, `state rm` de
  una instancia `tainted`, cuotas o presupuesto hechos a mano) y «Reconstruir» (consola principal, Terraform opcional,
  siempre `scp` + `sudo bash` + P10). Verificar: un `node -e` encuentra «Anexo», «import», «state rm» y «Reconstruir».
- [ ] 5.2 [infra] `infra/README.md`, «Destino de staging real»: enlaces al README de Terraform, la forma de 12.7
  (unidad + temporizador) y los dos caminos de reconstrucción; las marcas «Pendiente (tarea)» de 35b se conservan.
  Verificar: un `node -e` encuentra `linkvault-metadata-guard.timer`, el enlace y el mismo número de «Pendiente (» que
  antes.
- [ ] 5.3 [infra] `docs/despliegue/RUNBOOK-DESPLIEGUE.md`: fase 1.3 (cuotas con `governance_enabled`) y fase 2
  (Terraform, `host-key.sh`, `--phase host`). Verificar: un `node -e` encuentra `--phase host` y `governance_enabled`.
- [ ] 5.4 [infra] Solo con 3.5 y 6.2 cerradas: `docs/runbooks/oracle-cloud-a1.md` §2.4 y §4-10 pasan al anexo «Camino
  manual (sin Terraform)», marcado como no soportado; §6 en términos de `apply`; la lista de comprobación se ajusta.
  Verificar: un `node -e` encuentra el anexo y «un `apply` es un intento», y no encuentra `iptables -I INPUT` fuera del
  anexo.
- [ ] 5.5 [infra] `openspec/changes/staging-host/tasks.md`: una línea «Cómo se cumple (staging-host-iac): …» bajo 5.2,
  5.3, 5.4, 5.5, 5.6, 5.7, 5.10, 9.1, 9.2, 9.3 y 12.7, según D11, sin tocar sus verificaciones. Verificar: un `node -e`
  cuenta 11 líneas y el `diff` no tiene líneas eliminadas.
- [ ] 5.6 [infra] `docs/adr/ADR-073.md` a «Aceptado» con fecha y respuestas del owner, y los supuestos comprobados.
  Verificar: un `node -e` encuentra «Aceptado» y la fecha en su encabezado.

## 6. Ensayo de reconstrucción (con 35b 9.1-9.3)

Mismas condiciones que 35b 9.1: el commit y el `sha-<12>` desplegados anotados y **nada fusionado a `main`** hasta
cerrar 35b 9.4. Cada sesión cierra con 3.7.

- [ ] 6.1 [infra] Owner: «Replace boot volume» en la consola con la imagen Ubuntu 24.04 `aarch64` y «Preserve the boot
  volume» desmarcada; **primero** `tf.sh plan --refresh-only` y `tf.sh apply` de ese plan; **después** copiar a
  `terraform.tfvars` el `source_id` y el tamaño del volumen que quedaron en el estado, leídos con `node` de
  `terraform show -json` (C2; **nunca `--rebuild`** aquí); `host-key.sh --from-file` con el
  historial nuevo. Cumple 35b
  9.1 y la clave de 9.3. Verificar: lo que pide 35b 9.1 (mismo OCID y forma, IP `RESERVED`); *Boot Volumes* sin
  huérfanos; `node` compara la clave nueva con la anterior: distintas; `tf.sh plan` normal al final, sin cambios
  (anotar S12).
- [ ] 6.2 [infra] Owner, o un agente con su confirmación: `known_hosts` temporal con la clave nueva, `scp` del
  `host-setup.sh` actual y `sudo bash`, `--phase host`; actualizar `STAGING_SSH_HOST_KEY` y la huella de
  `infra/README.md`. Cumple 35b 9.2 y el resto de 9.3. Verificar: `STAGING-CHECK: OK` con P3 en `OK` (anotar S3) y P10
  en `OK`.
- [ ] 6.3 [infra] Owner, una sola vez y con la pila aún desechable: camino opcional por Terraform. `image_ocid` a la
  última imagen (si es la misma, se anota y se cierra la tarea), `tf.sh plan --rebuild`. Si la instancia sale como
  `["update"]`, `tf.sh apply` y después 6.2; si `prevent_destroy` lo detiene, se anota S2 como falso. Verificar:
  `terraform show -json` leído con `node` y S2 anotado; si se aplicó, lo mismo que 6.1 y 6.2.

## 7. Cierre

- [ ] 7.1 [infra] Fila 47 de `docs/design-v0.2.md` §6 con el estado (aprobada, implementada, PR). Verificar:
  `openspec validate staging-host-iac --strict --no-interactive` y `bash infra/ci/repo-checks.sh` salen 0, y un
  `node -e` encuentra el número de PR en la fila 47.
