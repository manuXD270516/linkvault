---
description: Comprobación de solo lectura del host de staging (fase 5 del runbook de despliegue y verificaciones de 35b)
argument-hint: <ip> [usuario-ssh] [commit] [--phase host] [--setup-sha <sha256>]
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
2) Fase `host` (host recién creado, sin la pila): si el pedido incluye `--phase host`, agregá `--phase host` al comando de abajo
   (y `--setup-sha <sha256>` si lo dan; sin él, P10 compara con el `host-setup.sh` del árbol de trabajo). Esa fase corre E9 y P1
   desde fuera y, por SSH, H1, P2-P10, H4 y H7, sin `sudo`. Son **regla de corte E9, P1, P3, P6 y P7**: si alguna da `FALLO`, parar y
   avisar (host inseguro o a medias; ver el README de `infra/staging/terraform/`). El valor efectivo de `sshd` (`sudo sshd -T`) no
   lo comprueba este comando: lo hace el owner (tarea 3.5 de `staging-host-iac`). Sin `--phase host` corre la fase completa de siempre.
   Corre, desde la raíz del repositorio y con la herramienta Bash:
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
