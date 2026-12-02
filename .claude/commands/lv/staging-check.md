---
description: Comprobación de solo lectura del host de staging (fase 5 del runbook de despliegue y verificaciones de 35b)
argument-hint: <ip> [usuario-ssh] [commit]
---
Argumentos: "$ARGUMENTS" → IP pública reservada, usuario de despliegue (opcional, por defecto `deploy`) y commit
desplegado (opcional). Si falta la IP, búscala en `infra/README.md` («IP pública reservada»); si sigue «Pendiente»,
detente y dilo: el host todavía no existe (35b 5.2).

1) Fija la clave del host antes de conectar. Lee la «Huella (`SHA256:…`) de la clave del host» de `infra/README.md`
   (35b 5.6). Si sigue «Pendiente», no conectes por SSH: corre solo la parte de fuera y dilo. Si está, obtén la clave
   con `ssh-keyscan -t ed25519 <ip>` a un `known_hosts` temporal en el scratchpad y compara su huella
   (`ssh-keygen -lf <tmp>`) con la anotada: solo si coinciden sigue con SSH; si no, detente y avisa (posible clave
   cambiada tras una reconstrucción, 35b 9.3, o un intermediario). Nunca uses `StrictHostKeyChecking=no` ni
   `accept-new`.
2) Corre, desde la raíz del repositorio y con la herramienta Bash:
   `bash infra/staging/check-host.sh --ip <ip> --ssh <usuario>@<ip> --known-hosts <tmp> [--commit <sha>]`.
   El script solo lee: no despliega, no reinicia nada y no imprime secretos.
3) Para cada fila `FALLO`, di qué tarea de 35b o qué fase de `docs/despliegue/RUNBOOK-DESPLIEGUE.md` la cubre, y si es
   una regla de corte (E4, E6, E9, H4 y H8 son la regla 5: parar). No intentes arreglar nada en el host: solo informa.
   Las filas `INFO` no fallan: E7h espera a `edge-security-headers` y E8 en «ACME staging» es lo esperado antes de 35b 6.9.
4) Si el usuario lo pide, guarda la tabla en la nota de la tarea de 35b que corresponda, sin la IP si la nota es pública.
5) Borra el `known_hosts` temporal.

Prohibido: `sudo`, escribir en el host, leer o mostrar `.env.staging`, `~/.docker/config.json` o cualquier secreto,
relanzar corridas de GitHub o cambiar secretos. Las falsaciones de 35b (6.5-6.7) no son parte de esta comprobación.

Termina con la tabla del script y su última línea exacta: "STAGING-CHECK: OK (n)" o "STAGING-CHECK: FALLO (ids)".
