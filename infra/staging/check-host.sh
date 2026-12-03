#!/usr/bin/env bash
# Comprobación de solo lectura del host de staging (35b; fase 5 de docs/despliegue/RUNBOOK-DESPLIEGUE.md).
# Corre en la máquina del operador (Git Bash, Linux o macOS) y la usa el comando /lv:staging-check.
#
# Uso:
#   bash infra/staging/check-host.sh --ip <a.b.c.d> [--ssh <usuario>@<ip>] [--known-hosts <archivo>]
#        [--dir /srv/linkvault-staging] [--commit <sha>] [--base <url>] [--skip-ports] [--phase host|stack]
#        [--setup-sha <sha256>]
#
#   --ip           IP pública reservada. El nombre es <ip-con-guiones>.sslip.io salvo que se pase --base.
#   --ssh          Destino SSH (el usuario de despliegue). Sin él, solo se hacen las comprobaciones de fuera.
#   --known-hosts  known_hosts con la clave fijada del host (`<ip> ssh-ed25519 …`). Sin él, el de siempre.
#                  Siempre con StrictHostKeyChecking=yes: una clave desconocida aborta, nunca se acepta sola.
#   --commit       Commit desplegado: compara la suma de docker-compose.prod.yml del host con la de ese commit.
#   --base         URL base alternativa (para probar el script contra un servidor local).
#   --skip-ports   No prueba los puertos de datos (útil contra un servidor local que los tenga abiertos).
#   --phase        `stack` (por defecto): la comprobación completa de 35b, con la pila desplegada.
#                  `host`: solo lo que debe cumplir un host recién creado, sin la pila (staging-host-iac, D9):
#                  E9 y P1 desde fuera y, con --ssh, H1, P2-P10, H4 y H7. E9, P1, P3, P6 y P7 son regla de corte.
#   --setup-sha    (fase host, con --ssh) sha256 esperado de /usr/local/sbin/linkvault-host-setup.sh en P10; sin él, el
#                  de infra/staging/terraform/host-setup.sh del árbol de trabajo.
#
# Garantías: no escribe nada en el host ni en el repositorio, no lee ni imprime secretos (de .env.staging solo
# mira los permisos; de ~/.docker/config.json solo cuenta si aparece ghcr.io) y no reintenta nada.
# Salida: una fila por comprobación (`OK`, `FALLO` o `INFO`) y la última línea exacta
# `STAGING-CHECK: OK (n)` o `STAGING-CHECK: FALLO (ids)`. Sale 0 solo si no hubo ningún FALLO.
set -u

IP='' SSH_DEST='' KNOWN_HOSTS='' DIR='/srv/linkvault-staging' COMMIT='' BASE='' SKIP_PORTS=0 PHASE=stack SETUP_SHA=''
usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --ip) IP="${2:-}"; shift 2 ;;
    --ssh) SSH_DEST="${2:-}"; shift 2 ;;
    --known-hosts) KNOWN_HOSTS="${2:-}"; shift 2 ;;
    --dir) DIR="${2:-}"; shift 2 ;;
    --commit) COMMIT="${2:-}"; shift 2 ;;
    --base) BASE="${2:-}"; shift 2 ;;
    --skip-ports) SKIP_PORTS=1; shift ;;
    --phase) PHASE="${2:-}"; shift 2 ;;
    --setup-sha) SETUP_SHA="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "argumento desconocido: $1" >&2; exit 2 ;;
  esac
done
[[ "$IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { echo "--ip <a.b.c.d> es obligatorio" >&2; exit 2; }
case "$SSH_DEST" in -*) echo "--ssh no puede empezar por '-'" >&2; exit 2 ;; esac
case "$DIR" in /*) ;; *) echo "--dir tiene que ser una ruta absoluta" >&2; exit 2 ;; esac
[[ "$DIR" =~ ^[A-Za-z0-9/_.-]+$ ]] || { echo "--dir solo admite letras, números y / _ . -" >&2; exit 2; }
case "$PHASE" in host|stack) ;; *) echo "--phase admite host o stack" >&2; exit 2 ;; esac
[ -z "$SETUP_SHA" ] || [[ "$SETUP_SHA" =~ ^[0-9a-f]{64}$ ]] || { echo "--setup-sha espera un sha256 en hexadecimal (64 caracteres)" >&2; exit 2; }
[ -z "$KNOWN_HOSTS" ] || [ -f "$KNOWN_HOSTS" ] || { echo "no existe --known-hosts $KNOWN_HOSTS" >&2; exit 2; }

NAME="${IP//./-}.sslip.io"
[ -n "$BASE" ] || BASE="https://$NAME"
BASE="${BASE%/}"
HOSTPORT="${BASE#*://}"; HOSTPORT="${HOSTPORT%%/*}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FAILS='' PASSES=0

row() { # id estado comprobación detalle
  printf '| %-4s | %-5s | %s | %s |\n' "$1" "$2" "$3" "$4"
  case "$2" in FALLO) FAILS="$FAILS $1" ;; OK) PASSES=$((PASSES + 1)) ;; esac
}
check() { if [ "$2" = 1 ]; then row "$1" OK "$3" "$4"; else row "$1" FALLO "$3" "$4"; fi; }
fetch() { # ruta → $TMP/b (cuerpo), $TMP/h (cabeceras); imprime "código ip"
  curl -sS --max-time 10 -D "$TMP/h" -o "$TMP/b" -w '%{http_code} %{remote_ip}' "$BASE$1" 2>/dev/null || echo "000 -"
}
header() { tr -d '\r' < "$TMP/h" | grep -i "^$1:" | head -1 | cut -d: -f2- | sed 's/^ *//'; }

echo "Staging: $BASE (IP $IP)$( [ -n "$SSH_DEST" ] && echo ", host por SSH: $SSH_DEST")"
echo
echo '| id   | estado | comprobación | detalle |'
echo '|------|-------|--------------|---------|'

# --- Desde fuera -------------------------------------------------------------------------------------------
if [ "$PHASE" = stack ]; then
  read -r code rip <<<"$(fetch /)"
  ok=0; [ "$code" = 200 ] && grep -q '<lv-root' "$TMP/b" && ok=1
  check E1 "$ok" "\`/\` sirve el SPA" "HTTP $code$( [ "$ok" = 1 ] || echo ', sin <lv-root')"
  if [[ "$BASE" == https://*.sslip.io ]]; then
    ok=0; [ "$rip" = "$IP" ] && ok=1
    check E2 "$ok" "el nombre resuelve a la IP reservada" "remote_ip=$rip"
  fi

  read -r code _ <<<"$(fetch /login)"
  ok=0; [ "$code" = 200 ] && grep -q '<lv-root' "$TMP/b" && ok=1
  check E3 "$ok" "\`/login\` es el documento del SPA (35b 6.10)" "HTTP $code"

  read -r code _ <<<"$(fetch /api/users/me)"
  ct="$(header content-type)"
  ok=0; [ "$code" = 401 ] && [[ "$ct" == application/json* ]] && ok=1
  check E4 "$ok" "ruta protegida sin sesión da 401 JSON de \`api\`" "HTTP $code, ${ct:-sin content-type}"

  read -r code _ <<<"$(fetch /p/staging-check-no-existe)"
  ct="$(header content-type)"
  ok=0; [[ "$ct" == application/json* ]] && ok=1
  check E5 "$ok" "\`/p/…\` lo atiende \`api\` (JSON, no HTML; 35b 6.10)" "HTTP $code, ${ct:-sin content-type}"

  for p in /metrics /health /health/live; do
    read -r code _ <<<"$(fetch "$p")"
    ok=1; grep -qE '"status"|^# (HELP|TYPE) ' "$TMP/b" && ok=0
    check "E6${p//[^a-z]/}" "$ok" "\`$p\` no es público (35b 9.5)" "HTTP $code$( [ "$ok" = 1 ] || echo ', devuelve el cuerpo de api')"
  done

  fetch /unirse >/dev/null
  rp="$(header referrer-policy)"
  ok=0; [ "$rp" = no-referrer ] && ok=1
  check E7 "$ok" "\`Referrer-Policy: no-referrer\` en el SPA (35b 6.11)" "${rp:-ausente}"
  for h in strict-transport-security content-security-policy x-frame-options x-content-type-options permissions-policy cross-origin-opener-policy; do
    v="$(header "$h")"
    row E7h INFO "cabecera \`$h\` (edge-security-headers, fase 9)" "${v:-ausente}"
  done

  if [[ "$BASE" == https://* ]]; then
    issuer="$(openssl s_client -connect "$HOSTPORT" -servername "${HOSTPORT%%:*}" </dev/null 2>/dev/null \
      | openssl x509 -noout -issuer 2>/dev/null | sed 's/^issuer=//')"
    if [ -z "$issuer" ]; then row E8 FALLO "certificado TLS (35b 6.8-6.9)" "sin certificado"
    elif echo "$issuer" | grep -qiE 'staging|fake'; then row E8 INFO "certificado TLS (35b 6.8-6.9)" "ACME staging: $issuer"
    elif echo "$issuer" | grep -q "Let's Encrypt"; then row E8 OK "certificado TLS (35b 6.8-6.9)" "$issuer"
    else row E8 FALLO "certificado TLS (35b 6.8-6.9)" "$issuer"; fi
  fi
fi

# Clasifica una conexión TCP por el error del sistema (debate C3, N4): refused | open | filtered | other.
# «Connection refused» es lo que hace un host sin nada escuchando; el REJECT de la imagen de Oracle responde con ICMP
# host-prohibited, que el sistema informa como «No route to host», y un cortafuegos que descarta, con plazo agotado.
tcp_class() { # ip puerto
  local out rc
  if command -v timeout >/dev/null 2>&1; then
    out="$(timeout 6 bash -c "exec 3<>/dev/tcp/$1/$2" 2>&1)"; rc=$?
    TCP_VIA='/dev/tcp'
  elif command -v nc >/dev/null 2>&1; then
    out="$(nc -vz -w5 "$1" "$2" 2>&1)"; rc=$?
    TCP_VIA='nc'
  else
    out="$(curl -sS --connect-timeout 6 -o /dev/null "http://$1:$2/" 2>&1)"; rc=$?
    TCP_VIA='curl, que no distingue el rechazo del ICMP'
    if [ "$rc" = 7 ]; then TCP_CLASS=other; return; fi
  fi
  if [ "$rc" = 0 ]; then TCP_CLASS=open
  elif [ "$rc" = 124 ] || grep -qiE 'timed out|timeout|plazo' <<<"$out"; then TCP_CLASS=filtered
  elif grep -qiE 'refused|rechazad' <<<"$out"; then TCP_CLASS=refused
  elif grep -qiE 'no route to host|unreachable|prohibited' <<<"$out"; then TCP_CLASS=filtered
  else TCP_CLASS=other; fi
}

if [ "$SKIP_PORTS" = 0 ]; then
  CUT=''; [ "$PHASE" = host ] && CUT=' [regla de corte]'
  for port in 27017 6379 8080; do
    # Solo la conexión TCP: con `curl telnet://`, un puerto abierto que no habla también acaba en tiempo agotado.
    ok=1; timeout 4 bash -c "exec 3<>/dev/tcp/$IP/$port" 2>/dev/null && ok=0
    check "E9" "$ok" "puerto $port cerrado desde fuera (35b 5.5)$CUT" "$( [ "$ok" = 1 ] && echo 'sin conexión' || echo 'ACEPTA conexiones')"
  done
fi

if [ "$PHASE" = host ]; then
  for port in 80 443; do
    tcp_class "$IP" "$port"
    case "$TCP_CLASS" in
      refused) row P1 OK "puerto $port no filtrado: responde con conexión rechazada (35b 5.5) [regla de corte]" "Connection refused (vía $TCP_VIA)" ;;
      open) row P1 OK "puerto $port no filtrado: hay un servicio escuchando (35b 5.5) [regla de corte]" "conexión aceptada (vía $TCP_VIA)" ;;
      filtered) row P1 FALLO "puerto $port filtrado: sin respuesta o con ICMP prohibido (35b 5.5) [regla de corte]" "falta la regla de iptables o de la lista de seguridad (vía $TCP_VIA)" ;;
      *) row P1 FALLO "puerto $port: no se pudo clasificar la conexión (35b 5.5) [regla de corte]" "error distinto de rechazo y de plazo (vía $TCP_VIA)" ;;
    esac
  done
fi

# --- En el host, por SSH -------------------------------------------------------------------------------------
if [ -n "$SSH_DEST" ]; then
  SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10)
  [ -n "$KNOWN_HOSTS" ] && SSH_OPTS+=(-o "UserKnownHostsFile=$KNOWN_HOSTS")

  # SSH sin contraseña: el servidor no debe ofrecer `password` ni `keyboard-interactive`.
  methods="$(ssh "${SSH_OPTS[@]}" -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive \
    -- "$SSH_DEST" true 2>&1 | grep -o 'Permission denied ([^)]*)' | head -1)"
  ok=0; [ -n "$methods" ] && ! echo "$methods" | grep -qE 'password|keyboard-interactive' && ok=1
  check H1 "$ok" "SSH solo con clave (35b 5.4)" "${methods:-sin respuesta del servidor}"

  if [ "$PHASE" = host ]; then
    # Fase host: solo lecturas, sin sudo (staging-host-iac D9). Imprime líneas CLAVE=valor.
    REMOTE_HOST=$(cat <<'EOF_REMOTE_HOST'
set -u
d="$1"
echo "ARCH=$(uname -m)"
echo "NPROC=$(nproc 2>/dev/null)"
echo "MEMKB=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)"
j="$(cloud-init status --format json 2>/dev/null | tr -d '\n')"
echo "CI_STATUS=$(printf '%s' "$j" | grep -o '"status": *"[^"]*"' | head -1 | sed 's/.*: *"\([^"]*\)"/\1/')"
echo "CI_ERRORS=$(printf '%s' "$j" | grep -o '"errors": *\[[^]]*\]' | head -1 | sed 's/.*\[\(.*\)\]/\1/' | tr -d ' ')"
echo "DOCKER=$(docker version --format '{{.Server.Version}}' 2>/dev/null)"
echo "COMPOSE=$(docker compose version --short 2>/dev/null)"
echo "BUILDX=$(docker buildx version 2>/dev/null | awk '{print $2}')"
echo "DEPLOY_GROUPS=$(id -nG deploy 2>/dev/null)"
echo "DEPLOY_SHELL=$(getent passwd deploy | cut -d: -f7)"
dropin=/etc/ssh/sshd_config.d
echo "SSHD_FIRST=$(ls "$dropin"/*.conf 2>/dev/null | sort | head -1 | xargs -r basename)"
n=0
for want in 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no'; do
  grep -qx "$want" "$dropin/01-linkvault.conf" 2>/dev/null && n=$((n + 1))
done
grep -Eq '^AllowUsers [a-z_][a-z0-9_-]* deploy$' "$dropin/01-linkvault.conf" 2>/dev/null && n=$((n + 1))
echo "SSHD_LINES=$n"
for u in fail2ban unattended-upgrades linkvault-metadata-guard.service linkvault-metadata-guard.timer; do
  k="$(echo "$u" | tr -c 'A-Za-z0-9\n' '_')"
  echo "ACTIVE_$k=$(systemctl is-active "$u" 2>/dev/null)"
  echo "ENABLED_$k=$(systemctl is-enabled "$u" 2>/dev/null)"
done
echo "RECHECK_FAILED=$(systemctl is-failed linkvault-metadata-guard-recheck.service 2>/dev/null)"
echo "TZ=$(timedatectl show -p Timezone --value 2>/dev/null)"
echo "DIR_OWNER=$(stat -c %U "$d" 2>/dev/null || echo missing)"
echo "SETUP_SHA=$(sha256sum /usr/local/sbin/linkvault-host-setup.sh 2>/dev/null | cut -d' ' -f1)"
if command -v ss >/dev/null 2>&1; then
  echo "LISTEN=$(ss -Htln | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|::1)' | sed 's/.*://' | sort -un | tr '\n' ' ')"
else echo "LISTEN=sin-ss"; fi
echo "META_HOST=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 -H 'Authorization: Bearer Oracle' http://169.254.169.254/opc/v2/instance/ 2>/dev/null)"
EOF_REMOTE_HOST
)
    if ssh "${SSH_OPTS[@]}" -- "$SSH_DEST" bash -s -- "$DIR" <<<"$REMOTE_HOST" > "$TMP/r" 2>"$TMP/e"; then
      get() { grep "^$1=" "$TMP/r" | head -1 | cut -d= -f2-; }
      CUT=' [regla de corte]'
      arch=$(get ARCH); cpus=$(get NPROC); kb=$(get MEMKB); ok=0
      [ "$arch" = aarch64 ] && [ "${cpus:-0}" = 2 ] && [ "${kb:-0}" -ge 11534336 ] && [ "${kb:-0}" -le 12582912 ] && ok=1
      check P2 "$ok" "aarch64, 2 CPU y MemTotal entre 11 y 12 GiB (35b 5.2)" "$arch, ${cpus:-?} CPU, ${kb:-?} kB"
      st=$(get CI_STATUS); er=$(get CI_ERRORS); ok=0; [ "$st" = done ] && [ -z "$er" ] && ok=1
      check P3 "$ok" "cloud-init terminó sin errores (status=done, errors vacío)$CUT" "status=${st:-?}${er:+, errors=$er}"
      v=$(get DOCKER); c=$(get COMPOSE); b=$(get BUILDX); ok=0; [ -n "$v" ] && [ -n "$c" ] && [ -n "$b" ] && ok=1
      check P4 "$ok" "docker, compose y buildx del repositorio oficial (35b 5.3)" "docker ${v:-?}, compose ${c:-?}, buildx ${b:-?}"
      g=$(get DEPLOY_GROUPS); sh=$(get DEPLOY_SHELL); ok=0; [[ " $g " == *" docker "* ]] && [ "$sh" = /bin/bash ] && ok=1
      check P5 "$ok" "\`deploy\` en el grupo docker y con /bin/bash (35b 5.4)" "grupos: ${g:-?}; shell: ${sh:-?}"
      f=$(get SSHD_FIRST); n=$(get SSHD_LINES); ok=0; [ "$f" = 01-linkvault.conf ] && [ "$n" = 4 ] && ok=1
      check P6 "$ok" "01-linkvault.conf es el primero de sshd_config.d y tiene las cuatro líneas (textual; el valor efectivo es \`sudo sshd -T\`, 3.5)$CUT" "primero: ${f:-?}; líneas: ${n:-?}/4"
      ok=1; why=''
      for u in fail2ban unattended_upgrades linkvault_metadata_guard_service linkvault_metadata_guard_timer; do
        a=$(get "ACTIVE_$u"); e=$(get "ENABLED_$u")
        if [ "$a" != active ] || [ "$e" != enabled ]; then ok=0; why="$why $u(${a:-?}/${e:-?})"; fi
      done
      [ "$(get RECHECK_FAILED)" = failed ] && { ok=0; why="$why recheck-failed"; }
      check P7 "$ok" "fail2ban, unattended-upgrades, linkvault-metadata-guard (.service y .timer) activos y habilitados, el recheck no \`failed\`$CUT" "${why:-todo activo y habilitado}"
      v=$(get TZ); ok=0; [ "$v" = UTC ] && ok=1
      check P8 "$ok" "zona horaria UTC (35b 5.3)" "${v:-?}"
      v=$(get DIR_OWNER); ok=0; [ "$v" = deploy ] && ok=1
      check P9 "$ok" "$DIR es de \`deploy\` (35b 5.7)" "${v:-?}"
      want="$SETUP_SHA"
      if [ -z "$want" ]; then want=$(sha256sum "${BASH_SOURCE[0]%/*}/terraform/host-setup.sh" 2>/dev/null | cut -d' ' -f1); fi
      v=$(get SETUP_SHA); ok=0; [ -n "$v" ] && [ "$v" = "$want" ] && ok=1
      check P10 "$ok" "el host-setup.sh instalado es el esperado (--setup-sha o el del árbol de trabajo)" "$( [ "$ok" = 1 ] && echo coincide || echo "host ${v:0:12}…, esperado ${want:0:12}…")"
      v=$(get LISTEN); ok=1; for p in $v; do case "$p" in 22|80|443) ;; *) ok=0 ;; esac; done
      check H4 "$ok" "fuera de loopback solo escuchan 22, 80 y 443" "${v:-nada}"
      v=$(get META_HOST); ok=0; [ -n "$v" ] && [ "$v" != 000 ] && ok=1
      check H7 "$ok" "el host llega a la dirección de metadatos (control positivo, 35b 12.7)" "HTTP $v"
    else
      row H2 FALLO "conexión SSH al host" "$(tr -d '\r' < "$TMP/e" | grep -v '^$' | tail -1)"
    fi
  else
    # Script remoto: solo lecturas; imprime líneas CLAVE=valor y nunca contenidos de ficheros con secretos.
    REMOTE=$(cat <<'EOF'
  set -u
  d="$1"
  echo "ENV_MODE=$(stat -c %a "$d/.env.staging" 2>/dev/null || echo missing)"
  echo "COMPOSE_SHA=$(sha256sum "$d/docker-compose.prod.yml" 2>/dev/null | cut -d' ' -f1)"
  echo "INCOMING=$(ls -d "$d"/.incoming-* 2>/dev/null | wc -l)"
  cfg="$HOME/.docker/config.json"
  n=0; [ -f "$cfg" ] && n=$(grep -c 'ghcr.io' "$cfg"); echo "GHCR_CRED=$n"
  ids=$(docker ps -q --filter "label=com.docker.compose.project.working_dir=$d")
  echo "CONTAINERS=$(echo "$ids" | grep -c .)"
  echo "NOT_HEALTHY=$(for i in $ids; do docker inspect -f '{{.Name}}={{if .State.Health}}{{.State.Health.Status}}{{else}}sin-healthcheck{{end}}' "$i"; done | grep -v '=healthy$' | sed 's#^/##' | tr '\n' ' ')"
  if command -v ss >/dev/null 2>&1; then
    echo "LISTEN=$(ss -Htln | awk '{print $4}' | grep -vE '^(127\.|\[::1\]|::1)' | sed 's/.*://' | sort -un | tr '\n' ' ')"
  else echo "LISTEN=sin-ss"; fi
  echo "MEM=$(free -m | awk '/^Mem:/{printf "%d/%d", $3, $2}')"
  echo "META_HOST=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 -H 'Authorization: Bearer Oracle' http://169.254.169.254/opc/v2/instance/ 2>/dev/null)"
  for svc in api worker; do
    c=$(docker ps -q --filter "label=com.docker.compose.project.working_dir=$d" --filter "label=com.docker.compose.service=$svc" | head -1)
    if [ -z "$c" ]; then echo "META_$svc=sin-contenedor"; continue; fi
    r=$(docker exec "$c" node -e "fetch('http://169.254.169.254/opc/v2/instance/',{signal:AbortSignal.timeout(3000)}).then(x=>console.log('http-'+x.status),e=>console.log('error'))" 2>/dev/null)
    echo "META_$svc=${r:-error}"
  done
EOF
  )
    if ssh "${SSH_OPTS[@]}" -- "$SSH_DEST" bash -s -- "$DIR" <<<"$REMOTE" > "$TMP/r" 2>"$TMP/e"; then
      get() { grep "^$1=" "$TMP/r" | head -1 | cut -d= -f2-; }
      v=$(get ENV_MODE); ok=0; [ "$v" = 600 ] && ok=1
      check H2 "$ok" "\`.env.staging\` con permisos 600 (35b 5.7)" "$v"
      n=$(get CONTAINERS); bad=$(get NOT_HEALTHY); ok=0; [ "${n:-0}" -gt 0 ] && [ -z "${bad// /}" ] && ok=1
      check H3 "$ok" "servicios de la pila \`healthy\` (35b 6.4)" "$n contenedores${bad:+; no healthy: $bad}"
      v=$(get LISTEN); ok=1; for p in $v; do case "$p" in 22|80|443) ;; *) ok=0 ;; esac; done
      check H4 "$ok" "fuera de loopback solo escuchan 22, 80 y 443" "${v:-nada}"
      v=$(get GHCR_CRED); ok=0; [ "$v" = 0 ] && ok=1
      check H5 "$ok" "sin credencial de ghcr.io guardada en el host (35b 6.4)" "apariciones: $v"
      v=$(get INCOMING); row H6 INFO "versiones de configuración en el host (\`.incoming-*\`)" "$v"
      v=$(get META_HOST); ok=0; [ -n "$v" ] && [ "$v" != 000 ] && ok=1
      check H7 "$ok" "el host llega a la dirección de metadatos (control positivo, 35b 12.7)" "HTTP $v"
      for svc in api worker; do
        v=$(get "META_$svc"); ok=0; [ "$v" = error ] && ok=1
        check H8 "$ok" "\`$svc\` no llega a la dirección de metadatos (35b 12.7)" "$v"
      done
      v=$(get MEM); used=${v%/*}; total=${v#*/}; ok=0
      [ -n "$total" ] && [ "$total" -gt 0 ] && [ $((used * 100 / total)) -lt 75 ] && ok=1
      check H9 "$ok" "memoria usada < 75 % (fase 4; medir en régimen)" "${used:-?} de ${total:-?} MiB"
      if [ -n "$COMMIT" ]; then
        want=$(git show "$COMMIT:docker-compose.prod.yml" 2>/dev/null | sha256sum | cut -d' ' -f1)
        v=$(get COMPOSE_SHA); ok=0; [ -n "$v" ] && [ "$v" = "$want" ] && ok=1
        check H10 "$ok" "\`docker-compose.prod.yml\` del host = el de \`$COMMIT\` (35b 6.4)" "$( [ "$ok" = 1 ] && echo coincide || echo "host ${v:0:12}…, commit ${want:0:12}…")"
      fi
    else
      row H2 FALLO "conexión SSH al host" "$(tr -d '\r' < "$TMP/e" | grep -v '^$' | tail -1)"
    fi
  fi
fi

echo
if [ -z "$FAILS" ]; then echo "STAGING-CHECK: OK ($PASSES)"; exit 0; fi
echo "STAGING-CHECK: FALLO ($(echo $FAILS | tr ' ' '\n' | sort -u | tr '\n' ' ' | sed 's/ $//'))"
exit 1
