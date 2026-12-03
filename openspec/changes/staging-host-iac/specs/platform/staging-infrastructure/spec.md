## Purpose

Describe como código el host de staging de Oracle Cloud Always Free (ADR-051, ADR-073): su red, su instancia, su
primer arranque y su reconstrucción, de modo que crearlo o reconstruirlo sea un `terraform apply` revisado seguido de
una comprobación de solo lectura, que las reglas de corte de costo las haga cumplir el código y que nada de la cuenta
llegue al repositorio público.

## ADDED Requirements

### Requirement: El host de staging se describe solo con recursos Always Free y la forma fija

El host de staging SHALL describirse en `infra/staging/terraform/` con el proveedor `oracle/oci` fijado en una versión
exacta y su fichero de bloqueo versionado. Los recursos gestionados SHALL pertenecer a una lista cerrada de tipos sin
coste (compartimento, cuota, presupuesto y alertas, VCN, Internet Gateway, tabla de rutas, subred, listas de seguridad,
instancia e IP pública). La instancia SHALL ser `VM.Standard.A1.Flex` con **2 OCPU y 12 GB** escritos como literales,
no como variables; su volumen de arranque SHALL tener entre 50 y 100 GB, el rendimiento por defecto y no conservarse al
terminar la instancia. Las cuotas de compartimento SHALL limitar el cómputo a A1 con 2 OCPU y 12 GB y los volúmenes a
200 GB. El presupuesto con sus alertas real y de pronóstico SHALL crearse solo cuando el owner indique que la cuenta
pasó a pago por uso. Una comprobación del repositorio SHALL fallar si el código se aparta de cualquiera de estas
reglas.

#### Scenario: La forma no se puede ampliar por error

- **GIVEN** un commit que cambia `ocpus = 2` por `ocpus = 4` en la instancia
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación `check-staging-terraform` SHALL fallar nombrando el fichero y la forma esperada

#### Scenario: Un recurso de un tipo no permitido

- **GIVEN** un commit que añade un `resource "oci_core_volume"` en `infra/staging/terraform/`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación SHALL fallar nombrando el tipo de recurso que no está en la lista

#### Scenario: Presupuesto solo con pago por uso

- **GIVEN** `payg_budget_enabled = false`
- **WHEN** el owner ejecuta `terraform plan`
- **THEN** el plan NO SHALL contener ningún `oci_budget_budget` ni `oci_budget_alert_rule`

### Requirement: La red del host solo abre 22, 80 y 443

La lista de seguridad asociada a la subred del host SHALL admitir ingreso solo por TCP 22, 80 y 443 y por ICMP tipo
3, y la lista de seguridad por defecto de la VCN SHALL quedar sin reglas. El cortafuegos del propio sistema SHALL
aceptar TCP 80 y 443 antes de su regla de rechazo, de forma persistente tras un reinicio. Ningún otro puerto SHALL ser
alcanzable desde fuera.

#### Scenario: Un puerto más en la lista de seguridad

- **GIVEN** un commit que añade una regla de ingreso TCP 8080 a la lista de seguridad
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación `check-staging-terraform` SHALL fallar nombrando el puerto

#### Scenario: Los puertos tras crear el host y reiniciarlo

- **GIVEN** un host recién creado con `terraform apply`, sin la pila desplegada
- **WHEN** el operador ejecuta `bash infra/staging/check-host.sh --phase host` antes y después de reiniciar la instancia
- **THEN** 80 y 443 SHALL responder con conexión rechazada y no filtrada en las dos corridas
- **AND** 27017, 6379 y 8080 NO SHALL aceptar conexiones en ninguna

### Requirement: El primer arranque deja el host listo para desplegar sin pasos manuales

El primer arranque SHALL ejecutar un único script idempotente versionado que deje el host con: zona UTC, sistema
actualizado y actualizaciones automáticas activas, las reglas de 80 y 443 guardadas **antes** de instalar Docker y
`fail2ban`, Docker Engine con Compose y Buildx del repositorio oficial de Docker, `fail2ban` con la jaula de `sshd`, el
usuario `deploy` solo con clave, shell `bash` y en el grupo `docker`, el fichero `/etc/ssh/sshd_config.d/01-linkvault.conf`
sin contraseñas ni `root` y con `AllowUsers`, y el directorio `/srv/linkvault-staging` de `deploy`. La regla que impide
a los contenedores llegar a `169.254.169.254` SHALL aplicarla una unidad de systemd que corre después de
`docker.service` cada vez que Docker arranca, y NO SHALL guardarse con `netfilter-persistent save`. Los datos de
arranque de la instancia NO SHALL contener secretos: solo claves públicas. El mismo script SHALL poder ejecutarse de
nuevo sobre un host vivo sin cambiar lo que ya está bien.

#### Scenario: El host recién creado pasa la comprobación de la fase host

- **GIVEN** un host creado con `terraform apply` y su clave fijada en un `known_hosts` temporal
- **WHEN** el operador ejecuta `bash infra/staging/check-host.sh --ip <ip> --ssh deploy@<ip> --known-hosts <tmp> --phase host`
- **THEN** la última línea SHALL ser `STAGING-CHECK: OK (n)`
- **AND** las filas de arquitectura, cloud-init, Docker, usuario, `sshd`, servicios, zona horaria y directorio SHALL
  estar en `OK`

#### Scenario: La regla de metadatos sobrevive a un reinicio sin guardarse con Docker arriba

- **GIVEN** el host creado y la pila desplegada por 35b
- **WHEN** se reinicia la instancia y se ejecuta `/lv:staging-check` completo
- **THEN** la fila H7 SHALL estar en `OK` (el host llega a la dirección de metadatos)
- **AND** las filas H8 de `api` y `worker` SHALL estar en `OK` (los contenedores no llegan)
- **AND** `/etc/iptables/rules.v4` NO SHALL contener ninguna cadena `DOCKER` ni `f2b-`

#### Scenario: El orden del script se rompe

- **GIVEN** un commit que mueve `netfilter-persistent save` después de la instalación de Docker en `host-setup.sh`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación `check-staging-terraform` SHALL fallar explicando el orden exigido

#### Scenario: Una clave privada en los datos de arranque

- **GIVEN** un commit que añade una línea con `PRIVATE KEY` a la plantilla de cloud-init
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación SHALL fallar sin imprimir el contenido de la línea

### Requirement: El estado y las credenciales de Terraform nunca entran en el repositorio

El estado de Terraform SHALL guardarse fuera del repositorio, en una ruta que no se escribe en ningún fichero
versionado, y SHALL copiarse tras cada `apply` al mismo sitio que la copia de `.env.staging`, comparando sumas. Las
credenciales SHALL leerse solo de la configuración de la CLI de OCI del operador. El repositorio SHALL ignorar
ficheros de estado, de plan, de variables con valores, de importación locales y `.terraform/`, y SHALL versionar solo
un ejemplo de variables con marcadores. Una comprobación del repositorio SHALL fallar si alguno de esos ficheros está
versionado o si el ejemplo contiene algo con forma de OCID o de dirección IP.

#### Scenario: Un fichero de estado añadido por error

- **GIVEN** un `infra/staging/terraform/terraform.tfstate` añadido al índice con `git add -f`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación SHALL fallar nombrando el fichero versionado

#### Scenario: Un OCID en el ejemplo de variables

- **GIVEN** un `terraform.tfvars.example` con un valor que empieza por `ocid1.`
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación SHALL fallar sin imprimir el valor

#### Scenario: Estado perdido

- **GIVEN** el host creado y el fichero de estado y su copia perdidos
- **WHEN** el operador sigue el procedimiento de `infra/staging/terraform/README.md`
- **THEN** SHALL recuperar el estado importando los recursos existentes
- **AND** el `terraform plan` siguiente SHALL salir sin cambios y sin crear ni destruir nada

### Requirement: Sin capacidad, cada intento lo lanza una persona

El proveedor SHALL configurarse sin reintentos automáticos. Un `terraform apply` que falla por falta de capacidad A1
SHALL terminar con el error tras un único intento y dejar creados solo recursos gratuitos que el siguiente intento
reutiliza. El dominio de disponibilidad SHALL elegirse por variable. Los intentos SHALL seguir el protocolo de 35b
(45 minutos por sesión, cada dominio, dos rondas, tres días) y NO SHALL lanzarse desde un bucle, una tarea programada
ni ninguna herramienta que reintente sola.

#### Scenario: Out of host capacity

- **GIVEN** un dominio de disponibilidad sin capacidad A1
- **WHEN** el owner ejecuta `terraform apply` con ese dominio
- **THEN** el comando SHALL terminar con el error de capacidad de Oracle sin reintentar
- **AND** la red y el compartimento SHALL quedar creados y un `plan` siguiente con otro dominio SHALL proponer solo la
  instancia y la IP

#### Scenario: Reintentos del proveedor encendidos

- **GIVEN** un commit que quita `disable_auto_retries = true` del bloque del proveedor
- **WHEN** se ejecuta `bash infra/ci/repo-checks.sh`
- **THEN** la comprobación `check-staging-terraform` SHALL fallar

### Requirement: La instancia y la IP reservada sobreviven a cambios y reconstrucciones

La instancia y la IP pública reservada SHALL declararse con protección contra destrucción, de modo que un plan que
destruya o reemplace cualquiera de las dos falle antes de aplicar nada. La imagen SHALL fijarse por variable y
cambiarse solo a propósito. Reconstruir el host SHALL reemplazar su volumen de arranque conservando la instancia, su
forma y su IP reservada, desde Terraform cuando el plan lo muestre como actualización en el lugar y desde la consola en
otro caso; el primer arranque del disco nuevo SHALL volver a ejecutar el script de preparación. Tras reconstruir, la
clave del host, el secreto `STAGING_SSH_HOST_KEY` y la huella anotada SHALL actualizarse.

#### Scenario: Un plan que reemplazaría la instancia

- **GIVEN** un cambio que fuerza el reemplazo de `oci_core_instance.staging`
- **WHEN** el owner ejecuta `terraform plan`
- **THEN** el plan SHALL fallar por la protección contra destrucción
- **AND** ningún recurso SHALL modificarse

#### Scenario: Reconstrucción ensayada

- **GIVEN** el host creado y sin pila, o con la pila de 35b antes de invitar
- **WHEN** el owner reemplaza el volumen de arranque por el camino que corresponda y espera al primer arranque
- **THEN** el OCID de la instancia, su forma y su IP reservada SHALL ser los mismos
- **AND** `check-host.sh --phase host` SHALL terminar en `STAGING-CHECK: OK` con la clave nueva fijada
- **AND** la clave del host nueva SHALL ser distinta de la anterior

### Requirement: La clave del host se obtiene por la API del proveedor

La clave pública `ed25519` del host SHALL obtenerse del historial de consola de la instancia por la API de OCI, con un
script de solo lectura que exige la marca de fin del primer arranque, acepta exactamente una línea `ssh-ed25519` y
borra los temporales y la captura. Nunca SHALL obtenerse por la red del propio host (`ssh-keyscan` o aceptando la
primera conexión).

#### Scenario: Primer arranque sin terminar

- **GIVEN** una instancia cuyo primer arranque todavía no imprimió la marca de fin
- **WHEN** el owner ejecuta `infra/staging/host-key.sh`
- **THEN** el script SHALL salir con código distinto de 0 indicando que se repita más tarde
- **AND** NO SHALL reintentar por su cuenta

#### Scenario: Clave obtenida y comprobada

- **GIVEN** una instancia con el primer arranque terminado
- **WHEN** el owner ejecuta `infra/staging/host-key.sh` y fija la clave que imprime en un `known_hosts` temporal
- **THEN** `ssh -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<tmp> deploy@<ip> true` SHALL salir 0
- **AND** con otra clave `ed25519` en su lugar SHALL salir distinto de 0 con `Host key verification failed`

### Requirement: El código del host se comprueba sin credenciales

La integración continua SHALL comprobar el formato y la validez del código de Terraform y SHALL ejecutar sus tests de
plan contra un proveedor simulado, con la versión fijada de Terraform, descargada y comprobada por su suma, sin
credenciales de la nube y sin hablar con Oracle. Ningún workflow SHALL ejecutar `terraform plan` ni `apply` contra la
cuenta.

#### Scenario: Un test de plan detecta una IP efímera

- **GIVEN** un pull request que pone `assign_public_ip = true` en la VNIC de la instancia
- **WHEN** corre `ci.yml`
- **THEN** el job `terraform-static` SHALL fallar en `terraform test`, en el caso `public_ip_is_reserved_without_ephemeral`

#### Scenario: HCL mal formateado

- **GIVEN** un pull request que deja un `.tf` sin formatear
- **WHEN** corre `ci.yml`
- **THEN** el job `terraform-static` SHALL fallar en `terraform fmt -check`

#### Scenario: Sin credenciales

- **WHEN** corre el job `terraform-static`
- **THEN** NO SHALL leer ningún secreto del repositorio
- **AND** SHALL terminar `terraform validate` sin configuración de OCI
