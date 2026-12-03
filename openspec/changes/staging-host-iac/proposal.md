## Why

El servidor de staging de 35b (`staging-host`, fila 35b) todavía no existe, y crearlo es hoy una secuencia de unos
cuarenta pasos de consola y de terminal que el owner hace a mano: los §4-10 de `docs/runbooks/oracle-cloud-a1.md`
(VCN, instancia A1, reglas `iptables` en un orden que importa, IP reservada quitando primero la efímera, Docker,
usuario `deploy`, `sshd`, `fail2ban`), más la regla de la dirección de metadatos de 35b 12.7, cuya persistencia
todavía no está fijada (`infra/README.md`: «la forma exacta se fija y se anota en 12.7»).

Tres problemas salen de que eso sea manual:

1. **La reconstrucción repite los mismos pasos a mano.** El ensayo de 35b (9.1-9.4) reemplaza el volumen de arranque y
   rehace a mano Docker, el usuario, el cortafuegos, la clave del host y la regla de metadatos. Un texto seguido a mano
   deriva, y el orden de `iptables` respecto de Docker es justo el detalle que se salta.
2. **La regla de corte de la forma no tiene nada que la haga cumplir.** «Exactamente 2 OCPU / 12 GB» y «nada fuera de
   Always Free» (`RUNBOOK-DESPLIEGUE.md`, reglas 2 y 3) dependen de elegir bien en un formulario que ofrece más.
3. **Lo configurado no se puede revisar** sin entrar al host.

El owner pidió (2026-12-03) describir esa parte como código. Es una **enmienda a 35b, no un reemplazo**: 35b sigue
siendo el dueño de los secretos, el despliegue, el correo, la medición y las invitaciones.

**Lo que este change no hace** (debate ronda 1, PO-4): no desbloquea la cuenta de Brevo ni la decisión de pago por
uso, que siguen siendo del owner, y no automatiza la búsqueda de capacidad A1: cada intento lo sigue lanzando una
persona. Si en dos sesiones del owner Terraform no da un host, se vuelve al runbook manual sin rehacer nada (Q6).

## What Changes

**Tramo 1, lo mínimo para crear el host:**

- **Terraform en `infra/staging/terraform/`**, proveedor `oracle/oci` **9.15.0** exacto, un solo bloque de proveedor y
  reintentos automáticos apagados: compartimento, VCN, subred pública, IGW, tabla de rutas, lista de seguridad con solo
  TCP 22/80/443, la instancia `VM.Standard.A1.Flex` con **2 OCPU / 12 GB literales** en la región de origen, volumen de
  arranque de 50-100 GB que nunca se conserva, y una **IP reservada** sin pasar por una efímera. La instancia y la IP
  llevan `prevent_destroy`. Tests de plan con proveedor simulado (`terraform test`).
- **cloud-init entrega un único `host-setup.sh` idempotente** en base64 (sin plantillas): UTC, actualizaciones,
  `iptables` 80/443 (guardadas con `save` solo si Docker no está instalado; con Docker, edición validada de
  `rules.v4`), Docker oficial, `fail2ban`, usuario `deploy`, `01-linkvault.conf` con `AllowUsers`,
  `/srv/linkvault-staging`, la regla 12.7 como **unidad y temporizador de systemd** tras `docker.service`, y una marca
  de fin en la consola solo si todo salió bien. Sin secretos: solo claves públicas.
- **`tf.sh`** (comprueba, planifica y aplica; se niega con el estado dentro del repositorio) y **`plan-check.mjs`**
  (rechaza en cada `apply` cualquier destrucción o reemplazo, un cambio del disco sin `--rebuild`, tipos fuera de la
  lista y el proveedor sin fijar o con reintentos).
- **Clave de API de OCI por sesión**, creada en la consola con MFA y borrada al terminar; ninguna activa antes de
  pagar por uso. La CLI `oci` es opcional.
- **Clave del host** con `host-key.sh --from-file` sobre el historial de consola copiado desde la web.
- **`check-host.sh --phase host`** / `/lv:staging-check --phase host` como cierre de cada `apply` y de cada
  reconstrucción.
- **Estado local fuera del repositorio**, copiado con `terraform.tfvars` junto a la copia de `.env.staging` (Q4).
- **Un `apply` es un intento** ante «Out of host capacity», dentro del protocolo de 35b 5.2.

**Tramo 2, con el host creado:**

- Un guardia en `repo-checks` (no cacheado) para lo que ni los tests ni el plan ven: estado o variables versionados,
  claves privadas, OCID o IP en el ejemplo, la forma literal, la estructura (módulos, `count`, alias), el orden del
  script, plantillas, `\r` y tamaño del `user_data`.
- `cd-staging` deja de lanzarse por cambios solo en `infra/staging/terraform/**`.
- Cuotas (y presupuesto si hay pago por uso) en `governance.tf`, aplicadas **con la decisión de 35b 5.10** (Q2).
- Reconstrucción ensayada por **«Replace boot volume» en la consola** (la de 35b D14) más el script actual por `scp`;
  la vía Terraform, opcional y probada una vez.
- Documentación completa y **ADR-073**. El runbook manual sigue vigente como alternativa hasta que la creación y la
  reconstrucción por este camino estén comprobadas.

**Fuera de alcance:** la cuenta, el MFA, el paso a pago por uso y el estimador; Brevo; los secretos de la aplicación y
del CD, `.env.staging`, la credencial del registro y el despliegue (35b 5.7-5.9 y grupo 6); el respaldo; producción;
desplegar con Terraform; el job de CI de Terraform (diferido a 35c, Q3); cualquier recurso fuera de Always Free.

## Precedencia (fila 35)

Toca `infra/`, `tools/repo-checks`, `cd-staging.yml` (una línea de `paths-ignore`), `.claude/commands/lv/` y docs,
nunca `apps/**`, `libs/**` ni `ci.yml`. No es de la clase de ADR-055 §1: es trabajo **de la propia fila 35**, una
enmienda a 35b. Cuándo se fusiona con `main` congelado es la **Q1 del `design.md` (bloqueante)**; el `apply` puede
hacerse desde la rama antes de fusionar. Queda como candidata fuera de `openspec-changes.yaml`, igual que las filas
37-46.

## Capabilities

### New Capabilities

- `platform/staging-infrastructure`: el host de staging como código (recursos Always Free, red, primer arranque,
  estado y credenciales, capacidad, reconstrucción, clave del host y comprobaciones).

### Modified Capabilities

- `platform/ci-pipeline`: «CD a staging omitido en fusiones solo de documentación» suma `infra/staging/terraform/**`.

## Impact

- **Infraestructura:** `infra/staging/terraform/` (nuevo: `*.tf`, `tests/*.tftest.hcl`, `cloud-init.yaml.tftpl`,
  `host-setup.sh`, `tf.sh`, `plan-check.mjs`, `terraform.tfvars.example`, `.terraform-version`, `.terraform.lock.hcl`,
  `README.md`), `infra/staging/host-key.sh` (nuevo), `infra/staging/check-host.sh` (fase `host`), `.gitignore`.
- **Guardias y CD:** `tools/repo-checks/src/staging-terraform.check.mjs` y su target; `paths-ignore` de
  `.github/workflows/cd-staging.yml`. `ci.yml` no cambia.
- **Docs:** `infra/README.md`, `docs/runbooks/oracle-cloud-a1.md`, `docs/despliegue/RUNBOOK-DESPLIEGUE.md`,
  `.claude/commands/lv/staging-check.md`, anotaciones en `openspec/changes/staging-host/tasks.md`,
  `docs/adr/ADR-073.md`, una línea en ADR-051 y la fila **47** de `docs/design-v0.2.md` §6.
- **Nube:** solo el owner, o un agente con su confirmación explícita por tarea.
- **Datos, API, imágenes, `apps/**` y `libs/**`:** ninguno.
- **Agentes:** `devops` (`[infra]`); las tareas «Owner:» las hace el owner.
