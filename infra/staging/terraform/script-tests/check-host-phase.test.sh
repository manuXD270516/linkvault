#!/usr/bin/env bash
# ===================================================================================================================
# Casos de `infra/staging/check-host.sh --phase host`, parte de fuera: E9 y P1 (tarea 2.6 de `staging-host-iac`,
# design D9, debate C3 y N4). P1 se clasifica por el error del sistema al abrir la conexión, no por un código de curl:
#   «Connection refused» = OK   |   «No route to host» (ICMP host-prohibited del REJECT de la imagen) o plazo = FALLO.
#
# Dos plataformas:
#   A. Aquí, en Git Bash / Linux del operador: rechazo (127.0.0.1, nada escuchando) y plazo agotado (192.0.2.1,
#      TEST-NET-1). El REJECT con ICMP no se puede reproducir desde Windows sin un host remoto, así que aquí NO se prueba.
#   B. En un contenedor Linux (imagen de host-setup.test.sh) contra dos contenedores desechables en una red propia:
#      uno sin nada en el 80/443 y otro con `REJECT --reject-with icmp-host-prohibited` en el 80 y el 443.
#
# Además compara las filas de la fase `stack` con las de la versión anterior del script (`git show ee0341c4:…` (el último commit antes de este change) o el
# fichero dado en $LV_OLD_CHECK_HOST) contra un servidor local: tienen que ser idénticas.
#
# Uso: bash infra/staging/terraform/script-tests/check-host-phase.test.sh [imagen]
# ===================================================================================================================
set -u
docker() { MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' command docker "$@"; }
here="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
root="$(cd "$here/../../../.." && pwd -P)"
rootw="$root"; command -v cygpath >/dev/null 2>&1 && rootw="$(cygpath -m "$root")"
script="$root/infra/staging/check-host.sh"
image="${1:-lv-hostsetup-test:tmp}"
W="$(mktemp -d)"
net="lv-p1-net-$$"
cleanup() {
  docker rm -f "lv-p1-refused-$$" "lv-p1-reject-$$" >/dev/null 2>&1
  docker network rm "$net" >/dev/null 2>&1
  [ -z "${srv_pid:-}" ] || kill "$srv_pid" 2>/dev/null
  rm -rf "$W"
}
trap cleanup EXIT
total=0; failed=0

p1_rows() { grep -E '^\| P1 ' "$1"; }
expect_p1() { # nombre salida-fichero "OK"|"FALLO" código-final-esperado(0|1)
  total=$((total + 1))
  local rows n_ok n_fail
  rows="$(p1_rows "$2")"
  n_ok=$(printf '%s\n' "$rows" | grep -c '| OK ')
  n_fail=$(printf '%s\n' "$rows" | grep -c '| FALLO ')
  if [ "$3" = OK ] && [ "$n_ok" = 2 ] && [ "$n_fail" = 0 ]; then echo "ok   $1"
  elif [ "$3" = FALLO ] && [ "$n_fail" = 2 ]; then echo "ok   $1"
  else echo "FAIL $1 (P1 OK=$n_ok FALLO=$n_fail, se esperaba $3 en las dos filas)"; sed 's/^/     | /' "$2"; failed=$((failed + 1)); fi
}

# --- A. Plataforma del operador ---------------------------------------------------------------------------------------
echo "# plataforma: $(uname -s)"
bash "$script" --ip 127.0.0.1 --phase host >"$W/a-refused" 2>&1
expect_p1 "p1_ok_on_refused[$(uname -s)]" "$W/a-refused" OK
bash "$script" --ip 192.0.2.1 --phase host >"$W/a-timeout" 2>&1
expect_p1 "p1_fails_on_timeout[$(uname -s)]" "$W/a-timeout" FALLO

# --- B. Contenedor Linux -----------------------------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1 && docker image inspect "$image" >/dev/null 2>&1; then

  docker network create "$net" >/dev/null
  docker run -d --name "lv-p1-refused-$$" --network "$net" "$image" sleep 600 >/dev/null
  docker run -d --name "lv-p1-reject-$$" --network "$net" --cap-add NET_ADMIN "$image" bash -c \
    'iptables -A INPUT -p tcp -m multiport --dports 80,443 -j REJECT --reject-with icmp-host-prohibited && sleep 600' >/dev/null
  sleep_until_rule() { docker exec "lv-p1-reject-$$" iptables -S INPUT 2>/dev/null | grep -q icmp-host-prohibited; }
  for _ in 1 2 3 4 5 6 7 8 9 10; do sleep_until_rule && break; sleep 1; done
  ip_of() { docker inspect -f '{{(index .NetworkSettings.Networks "'"$net"'").IPAddress}}' "$1"; }
  in_container() { # ip → corre la fase host desde un contenedor Linux
    docker run --rm --network "$net" -v "$rootw:/repo:ro" "$image" bash /repo/infra/staging/check-host.sh --ip "$1" --phase host 2>&1
  }
  in_container "$(ip_of "lv-p1-refused-$$")" >"$W/b-refused"
  expect_p1 "p1_ok_on_refused[linux-container]" "$W/b-refused" OK
  in_container "$(ip_of "lv-p1-reject-$$")" >"$W/b-reject"
  expect_p1 "p1_fails_on_icmp_reject[linux-container]" "$W/b-reject" FALLO
  in_container 192.0.2.1 >"$W/b-timeout"
  expect_p1 "p1_fails_on_timeout[linux-container]" "$W/b-timeout" FALLO
else
  echo "FAIL no hay docker o la imagen $image: no se prueba el contenedor Linux"; total=$((total + 1)); failed=$((failed + 1))
fi

# --- La fase `stack` no cambia sus filas -------------------------------------------------------------------------------
old="${LV_OLD_CHECK_HOST:-}"
if [ -z "$old" ]; then git -C "$rootw" show ee0341c4:infra/staging/check-host.sh >"$W/old.sh" 2>/dev/null && old="$W/old.sh"; fi
cat >"$W/server.mjs" <<'EOF'
import { createServer } from "node:http";
const s = createServer((req, res) => {
  const u = req.url;
  if (u === "/" || u === "/login" || u === "/unirse") { res.writeHead(200, { "content-type": "text/html", "referrer-policy": "no-referrer" }); res.end("<lv-root></lv-root>"); }
  else if (u === "/api/users/me") { res.writeHead(401, { "content-type": "application/json" }); res.end("{}"); }
  else { res.writeHead(404, { "content-type": "application/json" }); res.end("{}"); }
});
s.listen(Number(process.argv[2]), "127.0.0.1");
EOF
port=$((20000 + RANDOM % 20000))
node "$W/server.mjs" "$port" & srv_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:$port/" && break; sleep 0.3; done
total=$((total + 1))
if [ -n "$old" ]; then
  bash "$old" --ip 127.0.0.1 --base "http://127.0.0.1:$port" >"$W/stack-old" 2>&1
  bash "$script" --ip 127.0.0.1 --base "http://127.0.0.1:$port" >"$W/stack-new" 2>&1
  bash "$script" --ip 127.0.0.1 --base "http://127.0.0.1:$port" --phase stack >"$W/stack-new2" 2>&1
  if node -e 'const f=require("fs");const r=p=>f.readFileSync(p,"utf8");process.exit(r(process.argv[1])===r(process.argv[2])&&r(process.argv[1])===r(process.argv[3])&&/\| E1 /.test(r(process.argv[1]))?0:1)' "$W/stack-old" "$W/stack-new" "$W/stack-new2"; then
    echo "ok   stack_phase_rows_unchanged"
  else echo "FAIL stack_phase_rows_unchanged"; diff "$W/stack-old" "$W/stack-new" | sed 's/^/     | /'; failed=$((failed + 1)); fi
else echo "FAIL no encuentro la versión anterior de check-host.sh"; failed=$((failed + 1)); fi

echo "casos: $total, fallos: $failed"
[ "$failed" -eq 0 ]
