# Host de staging con Terraform

Describe como código el host de staging de Oracle Cloud Always Free (A1, 2 OCPU / 12 GB; ADR-051, ADR-073, change
`staging-host-iac`): red, instancia, IP reservada y primer arranque. **Lo ejecuta el owner**: ningún agente ni workflow
corre `plan` ni `apply` contra la cuenta. Este README es el mínimo para crear el host (tramo 1); el anexo de
recuperación y «Reconstruir» llegan con el tramo 2.

> **Repositorio público.** Aquí no va ninguna IP, OCID, región, nombre del tenancy ni salida de `terraform output`.
> Las salidas se vuelcan a un fichero fuera del repositorio y se leen con `node`.

## Si algo sale raro

1. **No ejecutes `terraform destroy`** ni borres nada a mano.
2. Mirá la consola de Oracle: qué existe y qué no (instancias, *Block Storage → Boot Volumes*, *Limits, Quotas and Usage*).
3. Si no está claro qué pasó, **volvé al runbook manual** (`docs/runbooks/oracle-cloud-a1.md`, §2.4 y §4-10, que siguen
   vigentes) y avisá. Se vuelve al runbook **solo por problemas de código, herramienta o cuenta** (Q6 del design): si dos
   sesiones del owner chocan con uno de esos y no hay host. **«Out of host capacity» no cuenta**: sigue el protocolo
   de «Sin capacidad», más abajo, y no se resuelve con el runbook manual, que tendría el mismo problema.
4. Si Terraform ya creó la red, el camino manual usa **su** VCN y **su** lista de seguridad `linkvault-staging`, no la
   por defecto (notas en §4 y §7 del runbook).

## Requisitos

- Terraform con la versión exacta de `.terraform-version` (el proveedor es `oracle/oci` 9.15.0, fijado en
  `.terraform.lock.hcl`). `tf.sh` se niega con otra versión.
- Git Bash (Windows), Linux o macOS; `node` para `plan-check.mjs`; `ssh` y `ssh-keygen`.
- La cuenta de Oracle ya creada con MFA (runbook §1-2). La CLI `oci` es **opcional**: nada del camino por defecto la
  necesita.
- El estado de Terraform **fuera de todo repositorio**: `export LV_TF_STATE=<carpeta fuera de git>/staging.tfstate`.
  `tf.sh plan` y `tf.sh apply` se niegan si falta o si cae dentro de cualquier work tree de git (este repositorio, el
  checkout principal u otro worktree), escrita como `C:\…`, `C:/…` o `/c/…`.
- `terraform.tfvars` a partir de `terraform.tfvars.example` (los valores van en un fichero que **no** se versiona).

## Clave de API de la sesión

Terraform necesita una clave de API de OCI, que equivale a administrar el tenancy y **no pide MFA**. Por eso vive una
sesión:

1. Entrá a la consola (con MFA) → *My profile → API keys → Add API key*; dejá el fichero de configuración en `~/.oci/`
   con su perfil y poné ese perfil en `config_file_profile` de `terraform.tfvars`.
2. Usala para `tf.sh plan` y `tf.sh apply`.
3. **Al terminar la sesión, borrala en la consola** y borrá el fichero (tarea 3.7). Antes de pasar a pago por uso no
   puede quedar ninguna clave de API activa.

**Excepción:** durante el protocolo de capacidad (más abajo) y **solo con la cuenta gratuita**, la clave puede quedar
entre sesiones hasta **3 días** desde que se creó. Se borra sí o sí al crearse el host, al agotarse el protocolo o
antes de pasar a pago por uso.

**Opción:** `auth = "SecurityToken"` con `oci session authenticate` (token de una hora obtenido por el navegador con
MFA). Exige **instalar la CLI `oci`**, por eso no es el camino por defecto.

**Los agentes no leen `~/.oci/**`.** Si una sesión con un agente toca este directorio, la clave de esa sesión se da por
expuesta. Se sugiere al owner (Q8) sumar por su cuenta una regla de denegación de lectura de `~/.oci/**` en la
configuración de permisos de Claude Code, como ya ocurre con `.env*`; este change no edita ninguna configuración de
permisos.

## Comandos: `tf.sh check|plan|apply`

Siempre por `infra/staging/terraform/tf.sh`; nunca `terraform plan` o `terraform apply` sueltos.

| Orden | Qué hace |
|---|---|
| `tf.sh check` | `fmt -check -recursive`, `init -backend=false`, `validate` y `test` con proveedor simulado. Sin credenciales ni red hacia Oracle. |
| `tf.sh plan` | Corre `check` antes y se niega si falla; luego `init` con el estado local, `plan -out` y `plan-check.mjs` sobre el plan. El plan queda al lado del estado. |
| `tf.sh plan --refresh-only` | Sincroniza el estado tras un cambio hecho en la consola; también pasa por `plan-check.mjs`. |
| `tf.sh apply` | Aplica **solo** el plan guardado que pasó `plan-check.mjs`, con las mismas opciones con que se planificó (`--rebuild`, `--allow-delete <dirección>`). Un plan se usa una vez. |

`plan-check.mjs` rechaza cualquier `delete` o `replace` (salvo `--allow-delete` de una cuota o un presupuesto), un tipo
de recurso fuera de la lista, una forma distinta de A1 2 OCPU / 12 GB, un cambio de disco sin `--rebuild` y los
reintentos del proveedor encendidos. Sin reintentos en ningún nivel: un `apply` es un intento.

## Sin capacidad

«Out of host capacity» es lo esperable en A1. El protocolo es el de 35b 5.2, sin cambios: **45 minutos por sesión**,
cada dominio de disponibilidad (`availability_domain_number` 1-3), dos rondas, anotando cada intento (hora, número de
dominio, línea de error sin OCID) en una nota acumulada; otro día, otra franja; tras tres días, al owner con la
decisión de 35b 5.10. **Prohibido** envolver `apply` en un bucle, un `watch`, una tarea programada o un «cazador» de
capacidad.

Cómo distinguir los errores:

- **`Out of host capacity` (500):** falta de capacidad. Seguí el protocolo. La red y el compartimento quedan creados y
  el intento siguiente los reutiliza. Después de cada intento fallido, revisá *Block Storage → Boot Volumes*: no debe
  haber volúmenes huérfanos.
- **`LimitExceeded` o `QuotaExceeded` (400):** un límite o una cuota de la cuenta. **No se reintenta**: mirá *Limits,
  Quotas and Usage*.
- **`409` con un nombre repetido:** hay un compartimento o una VCN con ese nombre creados antes. No se recrea: se
  importa (anexo, tramo 2).

## Clave del host

Cuando termine el primer arranque (sin reiniciar la instancia todavía):

1. Consola web → instancia → *More actions → Console history → Capture*; copiá el texto a un fichero **fuera del
   repositorio**.
2. `bash infra/staging/host-key.sh --from-file <historial>` imprime la clave sin comentario y su huella `SHA256:`. Se
   niega si falta `LINKVAULT-HOST-SETUP-OK`, si la última marca es `LINKVAULT-HOST-SETUP-FAILED step=<n>` o si no hay
   exactamente una línea `ssh-ed25519`. No reintenta.
3. La clave es el valor de `STAGING_SSH_HOST_KEY` y la huella va a `infra/README.md`. Nunca `ssh-keyscan`.

## Verificar el host: `--phase host`

```bash
bash infra/staging/check-host.sh --ip <ip> --ssh deploy@<ip> --known-hosts <known_hosts-temporal> --phase host
```

Solo lectura, sin `sudo`. E9, P1, P3, P6 y P7 son regla de corte. P10 compara el `host-setup.sh` instalado con el del
árbol de trabajo (o con `--setup-sha <sha256>`). El valor efectivo de `sshd` lo comprueba el owner aparte con
`sudo sshd -T` por SSH como `ubuntu` (tarea 3.5).

## Copia del estado

Tras **cada** sesión: copiar `staging.tfstate` y `terraform.tfvars` al mismo sitio que la copia de `.env.staging`,
comparando los `sha256` con `node`. Son lo que permite no perder el host (el anexo del tramo 2 explica cómo recuperarse
si faltan).

## Rotar la clave de `deploy`

1. Generar una clave nueva fuera del repositorio (`ssh-keygen -t ed25519 -N ""`).
2. Poner su pública en `deploy_ssh_public_key` de `terraform.tfvars` y en `/etc/linkvault/host-setup.env` del host.
3. Reejecutar `host-setup.sh` (`scp` con la clave del host fijada y `sudo bash`); reescribe `authorized_keys` con solo
   esa clave.
4. Actualizar el secreto `STAGING_SSH_KEY` y la huella anotada.

## Regla de fusión hasta 35c

Mientras no exista el job de CI de Terraform, un PR que cambie `infra/staging/terraform/**` solo se fusiona con
`tf.sh check` corrido sobre su cabeza y su resultado citado en la descripción del PR.
