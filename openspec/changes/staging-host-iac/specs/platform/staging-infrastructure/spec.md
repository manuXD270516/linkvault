## Purpose

Describe como código el host de staging de Oracle Cloud Always Free (ADR-051, ADR-073): su red, su instancia, su
primer arranque y su reconstrucción, de modo que crearlo o reconstruirlo sea un `apply` revisado y comprobado seguido
de una comprobación de solo lectura, que la regla de corte de la forma la hagan cumplir el código y sus comprobaciones,
y que nada de la cuenta llegue al repositorio público.

## ADDED Requirements

### Requirement: El host de staging se describe solo con recursos Always Free y la forma fija

El host de staging SHALL describirse en `infra/staging/terraform/` con el proveedor `oracle/oci` fijado en una versión
exacta, un solo bloque de proveedor sin alias y su fichero de bloqueo versionado. Los recursos SHALL pertenecer a una
lista cerrada de tipos sin coste (compartimento, VCN, Internet Gateway, tabla de rutas, subred, listas de seguridad,
instancia, IP pública, cuota, presupuesto y alertas). La instancia SHALL ser única, sin módulos ni `count`, `for_each`
o bloques dinámicos, `VM.Standard.A1.Flex` con **2 OCPU y 12 GB** escritos como literales, en la región de origen del
tenancy; su volumen de arranque SHALL tener entre 50 y 100 GB, el rendimiento por defecto y no conservarse ni al
terminar la instancia ni al reemplazarlo. Las cuotas SHALL crearse solo al tomar la decisión de pago por uso, y el
presupuesto con sus alertas real y de pronóstico solo si esa decisión es pasar a pago por uso. Cada plan SHALL
comprobarse antes de aplicarse y fallar si contiene un tipo de recurso fuera de la lista, o si sus valores
planificados no tienen exactamente una instancia con esa forma, ese rendimiento de disco y sin conservar el volumen.

#### Scenario: La forma no se puede ampliar por error

- **GIVEN** un commit que cambia `ocpus = 2` por `ocpus = 4` en la instancia, aunque deje la línea original comentada
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación `check-staging-terraform` SHALL fallar nombrando el fichero y la forma esperada

#### Scenario: Un recurso de un tipo no permitido en el plan

- **GIVEN** un plan que crea un `oci_core_volume`
- **WHEN** `tf.sh apply` ejecuta `plan-check.mjs` sobre ese plan
- **THEN** la comprobación SHALL fallar nombrando el tipo y `apply` NO SHALL ejecutarse

#### Scenario: Un plan con otra forma o una segunda instancia

- **GIVEN** un plan cuyo valor planificado tiene `ocpus` 4, o dos `oci_core_instance`
- **WHEN** `tf.sh apply` ejecuta `plan-check.mjs` sobre ese plan
- **THEN** la comprobación SHALL fallar y `apply` NO SHALL ejecutarse

#### Scenario: Región distinta de la de origen

- **GIVEN** `region` distinta de la región de origen del tenancy
- **WHEN** el owner ejecuta `tf.sh plan`
- **THEN** el plan SHALL fallar por la precondición de la instancia

#### Scenario: Sin cuotas ni presupuesto hasta la decisión de pago por uso

- **GIVEN** `governance_enabled = false` y `payg_budget_enabled = false`
- **WHEN** se ejecuta `terraform test`
- **THEN** el caso `no_governance_by_default` SHALL confirmar que el plan no contiene `oci_limits_quota`,
  `oci_budget_budget` ni `oci_budget_alert_rule`

### Requirement: La red del host solo abre 22, 80 y 443

La lista de seguridad asociada a la subred del host SHALL admitir ingreso solo por TCP 22, 80 y 443 y por ICMP tipo
3, y la lista de seguridad por defecto de la VCN SHALL quedar sin reglas. El cortafuegos del propio sistema SHALL
aceptar TCP 80 y 443 antes de su regla de rechazo, de forma persistente tras un reinicio. Ningún otro puerto SHALL ser
alcanzable desde fuera.

#### Scenario: Un puerto más en la lista de seguridad

- **GIVEN** un cambio que añade una regla de ingreso TCP 8080 a la lista de seguridad
- **WHEN** se ejecuta `tf.sh check`
- **THEN** el caso `security_list_opens_only_22_80_443` SHALL fallar

#### Scenario: Los puertos tras crear el host y reiniciarlo

- **GIVEN** un host recién creado, sin la pila desplegada
- **WHEN** el operador ejecuta `bash infra/staging/check-host.sh --phase host` antes y después de reiniciar la instancia
- **THEN** P1 SHALL estar en `OK` en las dos corridas: 80 y 443 responden con conexión rechazada, no filtrada
- **AND** E9 SHALL estar en `OK`: 27017, 6379 y 8080 no aceptan conexiones

### Requirement: El primer arranque deja el host listo para desplegar sin pasos manuales

El primer arranque SHALL entregar, sin pasarlo por una plantilla, un único script idempotente versionado y ejecutarlo.
El script SHALL dejar el host con: zona UTC, sistema actualizado y actualizaciones automáticas activas, las reglas de
80 y 443 antes del rechazo de INPUT, Docker Engine con Compose y Buildx del repositorio oficial de Docker, `fail2ban`
con la jaula de `sshd`, el usuario `deploy` solo con clave, shell `bash` y en el grupo `docker`, el fichero
`/etc/ssh/sshd_config.d/01-linkvault.conf` sin contraseñas ni `root` y con `AllowUsers`, y el directorio
`/srv/linkvault-staging` de `deploy`. SHALL instalarse a sí mismo en una ruta fija cuando se ejecuta desde otra, y
leer sus valores públicos línea a línea, sin ejecutarlos como shell. SHALL fallar si INPUT no tiene una regla de
rechazo. SHALL guardar las reglas con `netfilter-persistent save` solo si no hay cadenas ajenas a la imagen (`DOCKER*`,
`f2b-*`), y nunca recargar ni reiniciar `netfilter-persistent`; si las hay, SHALL editar el fichero de reglas de forma
idempotente, validarlo y aplicar en vivo. La regla que
impide a los contenedores llegar a `169.254.169.254` SHALL aplicarla una unidad de systemd que corre después de
`docker.service` y de `netfilter-persistent.service` y queda activa, y una segunda unidad, que no arranca Docker,
SHALL repetirla cada 5 minutos desde un temporizador. Solo si todo termina bien, el script SHALL escribir en la
consola una marca de fin con el `sha256` del propio script; si un paso falla, SHALL escribir en su lugar una marca de
fallo con el número de paso. Los datos de
arranque NO SHALL contener secretos: solo claves públicas.

#### Scenario: El host recién creado pasa la fase host

- **GIVEN** un host creado con `tf.sh apply` y su clave fijada en un `known_hosts` temporal
- **WHEN** el operador ejecuta `bash infra/staging/check-host.sh --ip <ip> --ssh deploy@<ip> --known-hosts <tmp> --phase host`
- **THEN** la última línea SHALL ser `STAGING-CHECK: OK (n)`
- **AND** E9, P1, P3, P6 y P7, que son regla de corte, SHALL estar en `OK`
- **AND** P10 SHALL estar en `OK`: el script instalado en el host es el `host-setup.sh` del árbol de trabajo

#### Scenario: Reejecutar el script en el host vivo

- **GIVEN** el host creado, con Docker instalado
- **WHEN** el operador copia `host-setup.sh` con la clave del host fijada y lo ejecuta con `sudo bash` por segunda vez
- **THEN** `iptables -S INPUT` SHALL ser idéntico antes y después
- **AND** `/etc/iptables/rules.v4` NO SHALL contener ninguna cadena `DOCKER` ni `f2b-`

#### Scenario: La regla de metadatos sobrevive a un reinicio

- **GIVEN** el host creado y la pila desplegada por 35b
- **WHEN** se reinicia la instancia y se ejecuta `/lv:staging-check` completo
- **THEN** la fila H7 SHALL estar en `OK` y las filas H8 de `api` y `worker` SHALL estar en `OK`

#### Scenario: El orden del script se rompe

- **GIVEN** un commit que mueve el paso de `iptables` detrás de la instalación de Docker dentro de `main`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación `check-staging-terraform` SHALL fallar explicando el orden exigido

#### Scenario: Un paso del script falla

- **GIVEN** un paso de `host-setup.sh` que termina con error
- **WHEN** el script se ejecuta
- **THEN** la consola SHALL mostrar `LINKVAULT-HOST-SETUP-FAILED step=<n>`
- **AND** NO SHALL mostrar `LINKVAULT-HOST-SETUP-OK` de esa ejecución

#### Scenario: Una imagen sin la regla de rechazo

- **GIVEN** un fichero de reglas sin `REJECT` en INPUT
- **WHEN** se ejecuta el paso de cortafuegos del script
- **THEN** el script SHALL terminar con error y sin escribir la marca de fin

#### Scenario: Una clave privada en los ficheros del host

- **GIVEN** un commit que añade una línea con `PRIVATE KEY` en `infra/staging/terraform/`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación SHALL fallar sin imprimir el contenido de la línea

### Requirement: El estado y las credenciales de Terraform nunca entran en el repositorio

El estado de Terraform SHALL guardarse fuera del repositorio, y `tf.sh` SHALL negarse a planificar o aplicar si la
ruta del estado, normalizada, está dentro de cualquier work tree de git o sin configurar. Tras cada sesión, el estado y `terraform.tfvars` SHALL
copiarse al mismo sitio que la copia de `.env.staging`, comparando sumas. Las credenciales SHALL ser una clave de API
creada para la sesión desde la consola y borrada al terminarla; solo durante el protocolo de capacidad y con la
cuenta gratuita, una clave MAY vivir entre sesiones hasta 3 días, y SHALL borrarse al crearse el host, al agotarse el
protocolo o antes de pasar a pago por uso. Antes de pasar a pago por uso NO SHALL quedar ninguna clave de API activa. El repositorio SHALL ignorar ficheros de estado, de plan, de variables con valores, de
importación locales y `.terraform/`, y SHALL versionar solo un ejemplo de variables con marcadores. Una comprobación
del repositorio, no cacheada, SHALL fallar si alguno de esos ficheros está versionado o si el ejemplo contiene algo
con forma de OCID o de dirección IP.

#### Scenario: Un fichero de estado añadido por error

- **GIVEN** un `infra/staging/terraform/terraform.tfstate` añadido al índice con `git add -f`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`, sin `--skip-nx-cache`
- **THEN** la comprobación SHALL fallar nombrando el fichero versionado

#### Scenario: Estado dentro del repositorio

- **GIVEN** un backend configurado con una ruta dentro del repositorio o de otro work tree de git, escrita como `C:…`
  o como `/c/…`
- **WHEN** el owner ejecuta `tf.sh plan`
- **THEN** `tf.sh` SHALL negarse sin llamar a `terraform plan`

#### Scenario: Un OCID en el ejemplo de variables

- **GIVEN** un `terraform.tfvars.example` con un valor que empieza por `ocid1.`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación SHALL fallar sin imprimir el valor

#### Scenario: Fin de una sesión con la nube

- **WHEN** el owner termina una sesión de `plan` o `apply` fuera del protocolo de capacidad
- **THEN** la consola NO SHALL mostrar ninguna clave de API activa
- **AND** las copias del estado y de `terraform.tfvars` SHALL tener la misma suma que los originales

#### Scenario: Estado perdido

- **GIVEN** el host creado y el fichero de estado y su copia perdidos
- **WHEN** el operador sigue el anexo de recuperación de `infra/staging/terraform/README.md`
- **THEN** SHALL recuperar el estado importando los recursos existentes
- **AND** el plan siguiente NO SHALL contener ninguna acción `destroy` ni `replace`

### Requirement: Sin capacidad, cada intento lo lanza una persona

El proveedor SHALL configurarse sin reintentos automáticos. Un `apply` que falla por falta de capacidad A1 SHALL
terminar con el error tras un único intento y dejar creados solo recursos gratuitos que el siguiente intento
reutiliza. El dominio de disponibilidad SHALL elegirse por variable, y el de fallo opcionalmente. Los intentos SHALL
seguir el protocolo de 35b (45 minutos por sesión, cada dominio, dos rondas, tres días), anotados en una nota
acumulada, y NO SHALL lanzarse desde un bucle, una tarea programada ni ninguna herramienta que reintente sola. Un
error de límite o de cuota de la cuenta NO SHALL tratarse como falta de capacidad. Si dos sesiones del owner chocan
con un problema de código, herramienta o cuenta y no hay host, SHALL volverse al runbook manual sin rehacer lo
creado; la falta de capacidad NO SHALL consumir ese plazo.

#### Scenario: Out of host capacity

- **GIVEN** un dominio de disponibilidad sin capacidad A1
- **WHEN** el owner ejecuta `tf.sh apply` con ese dominio
- **THEN** el comando SHALL terminar con el error de capacidad de Oracle sin reintentar
- **AND** un plan siguiente con otro dominio SHALL proponer solo la instancia y la IP

#### Scenario: Reintentos del proveedor encendidos

- **GIVEN** una configuración sin `disable_auto_retries = true`
- **WHEN** `tf.sh apply` ejecuta `plan-check.mjs`
- **THEN** la comprobación SHALL fallar y `apply` NO SHALL ejecutarse

### Requirement: La instancia y la IP reservada sobreviven a cambios y reconstrucciones

La instancia y la IP pública reservada SHALL declararse con protección contra destrucción. Cada `apply` SHALL
rechazar un plan con cualquier acción de destrucción o reemplazo, y uno que cambie el origen del disco de la
instancia salvo que se pida una reconstrucción; una destrucción SHALL admitirse solo para recursos de
gobernanza (cuotas y presupuesto) nombrados uno a uno. La imagen SHALL fijarse por variable. Reconstruir SHALL reemplazar el
volumen de arranque desde la consola sin conservar el anterior, conservando la instancia, su forma y su IP reservada,
tras sincronizar el estado sin pedir una reconstrucción y alinear después las variables con la imagen y
el tamaño que quedaron en el estado, y SHALL terminar copiando el script de preparación actual con la clave del host fijada y ejecutándolo; el camino por
Terraform SHALL ser opcional. Tras reconstruir, la clave del host, el secreto `STAGING_SSH_HOST_KEY` y la huella
anotada SHALL actualizarse.

#### Scenario: Un plan que reemplazaría la instancia

- **GIVEN** un cambio que fuerza el reemplazo de `oci_core_instance.staging`
- **WHEN** el owner ejecuta `tf.sh plan` y `tf.sh apply`
- **THEN** el plan o `plan-check.mjs` SHALL fallar y ningún recurso SHALL modificarse

#### Scenario: Cambio de imagen sin pedir reconstrucción

- **GIVEN** `image_ocid` cambiado a otra imagen
- **WHEN** el owner ejecuta `tf.sh apply` sin `--rebuild`
- **THEN** `plan-check.mjs` SHALL fallar por el cambio en `source_details`

#### Scenario: Apagar la gobernanza

- **GIVEN** un plan que destruye `oci_limits_quota.staging`
- **WHEN** el owner ejecuta `tf.sh apply` con `--allow-delete oci_limits_quota.staging`
- **THEN** `plan-check.mjs` SHALL aceptarlo
- **AND** con `--allow-delete oci_core_instance.staging` SHALL rechazar la opción

#### Scenario: Reconstrucción ensayada por consola

- **GIVEN** el host creado y la pila de 35b todavía desechable
- **WHEN** el owner reemplaza el volumen de arranque en la consola, sincroniza el estado con `tf.sh plan --refresh-only`, copia a `terraform.tfvars` la imagen y el tamaño que quedaron en el estado y ejecuta el script actual por `scp` y `sudo bash`
- **THEN** el OCID de la instancia, su forma y su IP reservada SHALL ser los mismos
- **AND** `check-host.sh --phase host` SHALL terminar en `STAGING-CHECK: OK` con la clave nueva fijada
- **AND** el plan siguiente SHALL salir sin cambios

### Requirement: La clave del host se obtiene por el proveedor

La clave pública `ed25519` del host SHALL obtenerse del historial de consola de la instancia, copiado desde la consola
web o, opcionalmente, capturado con la CLI de OCI, con un script de solo lectura que exige la marca de fin del script
de preparación, falla si el historial muestra la marca de fallo del script o un error de preparación —aunque haya
una marca de éxito anterior— y acepta exactamente una línea `ssh-ed25519`.
Nunca SHALL obtenerse por la red del propio host.

#### Scenario: Primer arranque sin terminar o fallido

- **GIVEN** un historial sin la marca `LINKVAULT-HOST-SETUP-OK`, o con `LINKVAULT-HOST-SETUP-FAILED step=<n>`
- **WHEN** el owner ejecuta `infra/staging/host-key.sh --from-file <historial>`
- **THEN** el script SHALL salir con código distinto de 0 y NO SHALL reintentar por su cuenta

#### Scenario: Clave obtenida y comprobada

- **GIVEN** un historial con la marca de fin y una sola línea `ssh-ed25519`
- **WHEN** el owner ejecuta `host-key.sh --from-file` y fija la clave en un `known_hosts` temporal
- **THEN** `ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<tmp> deploy@<ip> true` SHALL salir 0
- **AND** con otra clave `ed25519` en su lugar SHALL salir distinto de 0 con `Host key verification failed`

### Requirement: El código del host se comprueba sin credenciales antes de cada sesión

Antes de cada sesión con la nube, `tf.sh check` SHALL ejecutar `terraform fmt -check`, `validate` y `test` con la
versión fijada de Terraform y un proveedor simulado, sin credenciales ni llamadas a Oracle, y `tf.sh plan` SHALL
ejecutarlo antes y negarse si falla. Hasta 35c, un PR que cambie `infra/staging/terraform/**` SHALL fusionarse solo
con `tf.sh check` corrido sobre su cabeza y su resultado citado en la descripción del PR. Ningún workflow SHALL
ejecutar `plan` ni `apply` contra la cuenta. El job de CI de Terraform queda para 35c.

#### Scenario: Un test de plan detecta una IP efímera

- **GIVEN** un cambio que pone `assign_public_ip = true` en la VNIC de la instancia
- **WHEN** el owner ejecuta `tf.sh check`
- **THEN** SHALL fallar en el caso `public_ip_is_reserved_without_ephemeral`

#### Scenario: Versión de Terraform distinta

- **GIVEN** un `terraform` instalado de otra versión que la de `.terraform-version`
- **WHEN** el owner ejecuta `tf.sh plan`
- **THEN** `tf.sh` SHALL negarse sin llamar a `terraform plan`

#### Scenario: Plan con el código roto

- **GIVEN** un cambio que deja un `.tf` sin formatear
- **WHEN** el owner ejecuta `tf.sh plan`
- **THEN** `tf.sh` SHALL ejecutar `check`, fallar en `fmt` y no llamar a `terraform plan`
