## Why

El servidor de staging de 35b (`staging-host`, fila 35b) todavía no existe, y crearlo es hoy una secuencia de unos
cuarenta pasos de consola y de terminal que el owner hace a mano: los §4-10 de `docs/runbooks/oracle-cloud-a1.md`
(VCN, instancia A1, reglas `iptables` en un orden que importa, IP reservada quitando primero la efímera, Docker,
usuario `deploy`, `sshd`, `fail2ban`), más la regla de la dirección de metadatos de 35b 12.7, cuya persistencia
todavía no está fijada (`infra/README.md`, «Redes de la pila y dirección de metadatos»: «la forma exacta se fija y se
anota en 12.7»).

Tres problemas salen de que eso sea manual:

1. **La reconstrucción repite los mismos pasos a mano.** El ensayo de 35b (9.1-9.4) reemplaza el volumen de arranque y
   rehace a mano Docker, el usuario, el cortafuegos del sistema, la clave del host y la regla de metadatos. Es lo que
   la spec de 35b exige ensayar («El destino de staging se puede reconstruir desde la documentación»), pero un texto
   seguido a mano deriva en cuanto alguien se salta un paso, y el orden de `iptables` respecto de Docker es justo el
   tipo de detalle que se salta.
2. **Las reglas de corte de costo no tienen nada que las haga cumplir.** «Nada fuera de Always Free» y «exactamente
   2 OCPU / 12 GB» (`docs/despliegue/RUNBOOK-DESPLIEGUE.md`, reglas de corte 2 y 3) dependen de que el owner elija bien
   en un formulario de la consola, que además ofrece más.
3. **Lo que se configuró no se puede revisar.** Nadie puede leer en el repositorio cómo quedó la red o el `sshd` del
   host; solo se puede entrar y mirar.

El owner pidió (2026-12-03) describir esa parte como código para que crear y reconstruir el host sea
`terraform apply` más una verificación. Es una **enmienda a 35b, no un reemplazo**: 35b sigue siendo el dueño de los
secretos, el despliegue, el correo, la medición y las invitaciones.

## What Changes

- **Terraform en `infra/staging/terraform/`**, con el proveedor `oracle/oci` fijado en **9.15.0** y los reintentos
  automáticos del proveedor apagados: compartimento, VCN, subred pública, Internet Gateway, tabla de rutas, una lista
  de seguridad que solo abre TCP 22, 80 y 443, la instancia `VM.Standard.A1.Flex` con **2 OCPU / 12 GB** fijos en el
  código (no como variable), Ubuntu 24.04 `aarch64`, volumen de arranque de 50-100 GB con el rendimiento por defecto,
  y una **IP pública reservada** asignada sin pasar por una efímera. La instancia y la IP llevan `prevent_destroy`.
  Las cuotas de compartimento van en el código; el presupuesto con sus dos alertas, detrás de un interruptor que solo
  se enciende si el owner pasa a pago por uso (Q2).
- **cloud-init con un único script idempotente** (`host-setup.sh`), que el primer arranque ejecuta y que el operador
  puede volver a ejecutar por SSH: zona UTC, `unattended-upgrades`, reglas `iptables` de 80 y 443 antes del `REJECT`
  y guardadas **antes** de instalar nada que añada cadenas, Docker Engine con Compose y Buildx desde el repositorio
  oficial, `fail2ban`, usuario `deploy` solo con clave y en `docker`, `/etc/ssh/sshd_config.d/01-linkvault.conf` con
  `AllowUsers`, el directorio fijo `/srv/linkvault-staging` y la regla de 35b 12.7 como **unidad de systemd que corre
  después de `docker.service`**, nunca guardada con `netfilter-persistent save`. Sin secretos: solo claves públicas.
- **Estado de Terraform fuera del repositorio**, en la máquina del owner, con su copia junto a la de `.env.staging`
  (Q4). El repositorio es público: `.gitignore` y un guardia impiden versionar estado, variables con valores y
  `.terraform/`. Las credenciales son la clave de API de OCI de `~/.oci/config` del owner.
- **Capacidad A1 sin martillear:** cada `apply` es **un** intento en un dominio de disponibilidad que el owner elige
  por variable, dentro del protocolo de 35b 5.2 (45 minutos por sesión, cada dominio, dos rondas, tres días); ningún
  bucle, script de reintento ni reintento del proveedor.
- **Reconstrucción sin perder la capacidad:** el reemplazo del volumen de arranque se hace **desde Terraform** si el
  `plan` lo muestra como actualización en el lugar, o desde la consola como hoy si no; cloud-init rehace el host. La
  IP reservada sobrevive. La clave del host cambia siempre y `STAGING_SSH_HOST_KEY` se actualiza (como en 35b 9.3).
- **Clave del host por el proveedor, no por la red:** un script de solo lectura que captura el historial de consola
  con la CLI de OCI y extrae la línea `ssh-ed25519` de cloud-init (35b 5.6).
- **Verificación:** un guardia estático nuevo en `repo-checks` (tipos de recurso permitidos, forma 2/12 literal,
  puertos de la lista de seguridad, proveedor fijado, orden de cloud-init, nada de estado versionado), `terraform fmt`
  y `terraform validate` sin credenciales en `ci.yml` (Q3), y una fase `--phase host` de
  `infra/staging/check-host.sh` / `/lv:staging-check` que cierra el `apply` antes de que exista la pila.
- **Documentación:** `infra/staging/terraform/README.md` (operación), `infra/README.md` («Destino de staging real»),
  `docs/runbooks/oracle-cloud-a1.md` (§4-10 pasan a remitir a Terraform; queda la clave de API de OCI), la fase 2 de
  `docs/despliegue/RUNBOOK-DESPLIEGUE.md`, una anotación de una línea en las tareas de 35b que esto cumple y
  **ADR-073**.
- `cd-staging` deja de lanzarse por cambios solo en `infra/staging/terraform/**` (MODIFIED de «CD a staging omitido en
  fusiones solo de documentación»): ese código no entra en ninguna imagen ni en el host por el despliegue.

**Fuera de alcance:** la cuenta de Oracle, el MFA y el paso a pago por uso (consola, del owner; 35b 5.10); los
secretos de la aplicación y del CD, `.env.staging`, la credencial del registro y el despliegue (35b grupos 5.7-5.9 y
6); el respaldo (`staging-backups`); producción; mover el despliegue a Terraform; cualquier recurso fuera de Always
Free; DNS propio.

## Precedencia (fila 35)

Toca `infra/`, `tools/repo-checks`, `ci.yml`, `cd-staging.yml` (una línea de `paths-ignore`), `.claude/commands/lv/`
y docs, nunca `apps/**` ni `libs/**`. No es de la clase de ADR-055 §1 (que excluye despliegue y `platform/*`): es
trabajo **de la propia fila 35**, una enmienda a 35b. Cómo y cuándo se fusiona con `main` congelado entre PR-1b y PR-2
es la **Q1 del `design.md` (bloqueante)**. Queda como candidata fuera de `openspec-changes.yaml`, igual que las filas
37-46.

## Capabilities

### New Capabilities

- `platform/staging-infrastructure`: el host de staging como código (recursos Always Free, red, primer arranque,
  estado, capacidad, reconstrucción, clave del host y verificación).

### Modified Capabilities

- `platform/ci-pipeline`: «CD a staging omitido en fusiones solo de documentación» suma `infra/staging/terraform/**` a
  la lista.

## Impact

- **Código de infraestructura:** `infra/staging/terraform/` (nuevo: `*.tf`, `cloud-init.yaml.tftpl`, `host-setup.sh`,
  `terraform.tfvars.example`, `.terraform.lock.hcl`, `README.md`), `infra/staging/host-key.sh` (nuevo),
  `infra/staging/check-host.sh` (fase `host`), `.gitignore`.
- **Guardias y CI:** `tools/repo-checks/src/staging-terraform.check.mjs` y su target en `project.json`; un job nuevo en
  `.github/workflows/ci.yml`; `paths-ignore` de `.github/workflows/cd-staging.yml`.
- **Docs:** `infra/README.md`, `docs/runbooks/oracle-cloud-a1.md`, `docs/despliegue/RUNBOOK-DESPLIEGUE.md`,
  `.claude/commands/lv/staging-check.md`, anotaciones en `openspec/changes/staging-host/tasks.md`, `docs/adr/ADR-073.md`
  (nuevo), una línea en ADR-051 y la fila **47** de `docs/design-v0.2.md` §6.
- **Nube:** solo con el owner y su confirmación explícita, por tarea; nada se crea desde un agente ni desde CI.
- **Datos, API, imágenes y `apps/**`/`libs/**`:** ninguno.
- **Agentes:** `devops` (etiqueta `[infra]`); las tareas «Owner:» las hace el owner.
