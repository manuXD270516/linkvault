#!/usr/bin/env bash
# ===================================================================================================================
# Casos de `host-setup.sh` (tareas 2.1 y 2.2 de `staging-host-iac`). Corre DENTRO de un contenedor `ubuntu:24.04`
# desechable con `iptables`, `netfilter-persistent`, `openssh-server`, `systemd` y `node`, con `--cap-add NET_ADMIN`
# y el repositorio montado de solo lectura en /repo. Lo lanza `host-setup.test.sh`; no se ejecuta en el equipo del
# operador: toca `iptables` y `/usr/local/sbin`.
#
# Cada caso corre en un subshell propio y limpia su estado de `iptables`. La salida es una línea `ok <caso>` o
# `FAIL <caso>` por caso y, al final, `casos: <n>, fallos: <m>`; sale 0 solo sin fallos.
# ===================================================================================================================
set -u

SCRIPT=/repo/infra/staging/terraform/host-setup.sh
W=/tmp/lvtest
total=0
failed=0

report() { # nombre código
  total=$((total + 1))
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; failed=$((failed + 1)); fi
}
run_case() { # nombre función
  rm -rf "$W"; mkdir -p "$W/bin"
  iptables -F 2>/dev/null; iptables -X 2>/dev/null; iptables -P INPUT ACCEPT 2>/dev/null
  ( "$2" ) >"$W.out" 2>&1
  local rc=$?
  [ "$rc" -eq 0 ] || sed 's/^/     | /' "$W.out" | head -40
  report "$1" "$rc"
}

# --- Fixtures ---------------------------------------------------------------------------------------------------
write_rules_oracle() { # fichero [sin-reject]
  {
    echo '*filter'
    echo ':INPUT ACCEPT [0:0]'
    echo ':FORWARD ACCEPT [0:0]'
    echo ':OUTPUT ACCEPT [0:0]'
    echo '-A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT'
    echo '-A INPUT -p icmp -j ACCEPT'
    echo '-A INPUT -i lo -j ACCEPT'
    echo '-A INPUT -p udp -m udp --sport 123 -j ACCEPT'
    echo '-A INPUT -p tcp -m state --state NEW -m tcp --dport 22 -j ACCEPT'
    [ "${2:-}" = sin-reject ] || echo '-A INPUT -j REJECT --reject-with icmp-host-prohibited'
    echo '-A FORWARD -j REJECT --reject-with icmp-host-prohibited'
    echo 'COMMIT'
  } >"$1"
}
fake_netfilter_persistent() { # registra la llamada; `save` vuelca el estado vivo al fichero de reglas
  cat >"$W/bin/netfilter-persistent" <<'EOF'
#!/bin/sh
echo "$@" >> /tmp/lvtest/np.log
if [ "$1" = save ]; then iptables-save > "$LV_RULES_V4"; fi
EOF
  chmod +x "$W/bin/netfilter-persistent"
  : >"$W/np.log"
}
env_firewall() { # prepara rutas y PATH del caso
  export LV_RULES_V4="$W/rules.v4" LV_CONSOLE="$W/console" PATH="$W/bin:$PATH"
  : >"$LV_CONSOLE"
}
node_same() { node -e 'const f=require("fs");process.exit(f.readFileSync(process.argv[1],"utf8")===f.readFileSync(process.argv[2],"utf8")?0:1)' "$1" "$2"; }
load() { source "$SCRIPT" || return 1; declare -F main >/dev/null || return 1; }
# posición (línea) de un patrón en la salida de `iptables -S INPUT`
line_of() { iptables -S INPUT | grep -n -- "$1" | head -1 | cut -d: -f1; }

# --- Casos 2.1 --------------------------------------------------------------------------------------------------
case_bash_n() { bash -n "$SCRIPT"; }

case_firewall_adds_rules_before_reject() {
  env_firewall; fake_netfilter_persistent
  write_rules_oracle "$LV_RULES_V4"; iptables-restore <"$LV_RULES_V4"
  load || return 1; step_firewall
  r=$(line_of 'REJECT'); a80=$(line_of 'dport 80 .*ACCEPT'); a443=$(line_of 'dport 443 .*ACCEPT')
  [ -n "$a80" ] && [ -n "$a443" ] && [ "$a80" -lt "$r" ] && [ "$a443" -lt "$r" ] || { echo "orden: 80=$a80 443=$a443 reject=$r"; return 1; }
  grep -q '^save' "$W/np.log" || { echo "sin save sin cadenas ajenas"; return 1; }
}

case_firewall_is_idempotent() {
  env_firewall; fake_netfilter_persistent
  write_rules_oracle "$LV_RULES_V4"; iptables-restore <"$LV_RULES_V4"
  load || return 1; step_firewall
  iptables -C INPUT -p tcp -m state --state NEW --dport 443 -j ACCEPT || { echo "no añadió 443"; return 1; }
  cp "$LV_RULES_V4" "$W/after1"; iptables -S INPUT >"$W/live1"
  step_firewall
  iptables -S INPUT >"$W/live2"
  node_same "$LV_RULES_V4" "$W/after1" && node_same "$W/live1" "$W/live2"
}

case_firewall_edits_file_with_foreign_chains() { # rama «con cadenas ajenas»: sin save, edición del fichero + -I en vivo
  env_firewall; fake_netfilter_persistent
  write_rules_oracle "$LV_RULES_V4"; iptables-restore <"$LV_RULES_V4"
  iptables -N DOCKER-USER
  load || return 1; step_firewall
  ! grep -q '^save' "$W/np.log" || { echo "llamó a save con DOCKER-USER"; return 1; }
  r=$(grep -n -- '-j REJECT' "$LV_RULES_V4" | head -1 | cut -d: -f1)
  a80=$(grep -n -- '--dport 80 .*-j ACCEPT' "$LV_RULES_V4" | head -1 | cut -d: -f1)
  a443=$(grep -n -- '--dport 443 .*-j ACCEPT' "$LV_RULES_V4" | head -1 | cut -d: -f1)
  [ -n "$a80" ] && [ -n "$a443" ] && [ "$a80" -lt "$r" ] && [ "$a443" -lt "$r" ] || { echo "fichero: 80=$a80 443=$a443 reject=$r"; return 1; }
  ! grep -qE 'DOCKER|f2b-' "$LV_RULES_V4" || { echo "el fichero tiene cadenas ajenas"; return 1; }
  iptables -C INPUT -p tcp -m state --state NEW --dport 80 -j ACCEPT || { echo "no aplicó 80 en vivo"; return 1; }
  cp "$LV_RULES_V4" "$W/after1"; iptables -S INPUT >"$W/live1"
  step_firewall
  iptables -S INPUT >"$W/live2"
  node_same "$LV_RULES_V4" "$W/after1" && node_same "$W/live1" "$W/live2"
}

case_no_save_with_foreign_chains() { # f2b-sshd cargada → ningún save
  env_firewall; fake_netfilter_persistent
  write_rules_oracle "$LV_RULES_V4"; iptables-restore <"$LV_RULES_V4"
  iptables -N f2b-sshd
  load || return 1; step_firewall
  iptables -C INPUT -p tcp -m state --state NEW --dport 80 -j ACCEPT || { echo "no añadió 80"; return 1; }
  ! grep -q 'save' "$W/np.log" || { echo "llamó a save con f2b-sshd"; cat "$W/np.log"; return 1; }
}

case_fails_without_reject() {
  env_firewall; fake_netfilter_persistent
  write_rules_oracle "$LV_RULES_V4" sin-reject; iptables-restore <"$LV_RULES_V4"
  load || return 1
  # en un subshell: `die` hace `exit`
  ( step_firewall ) >"$W/fw.out" 2>&1 && { echo "no falló sin REJECT"; return 1; }
  grep -q 'no tiene una regla REJECT' "$W/fw.out" || { echo "falló por otra causa"; cat "$W/fw.out"; return 1; }
  grep -q 'LINKVAULT-HOST-SETUP-FAILED' "$LV_CONSOLE" || { echo "sin marca de fallo"; return 1; }
  ! grep -q 'LINKVAULT-HOST-SETUP-OK' "$LV_CONSOLE" || { echo "escribió la marca de fin"; return 1; }
  ! iptables -S INPUT | grep -q -- '--dport 80' || { echo "tocó INPUT antes de fallar"; return 1; }
}

case_rejects_malformed_env_line() {
  env_firewall
  rm -f /tmp/x
  printf 'DEPLOY_SSH_PUBLIC_KEY=$(touch /tmp/x)\nADMIN_USER=ubuntu\n' >"$W/host-setup.env"
  export LV_ENV_FILE="$W/host-setup.env"
  load || return 1
  ( read_env ) >"$W/env.out" 2>&1 && { echo "aceptó una línea malformada"; return 1; }
  grep -q 'formato inválido' "$W/env.out" || { echo "falló por otra causa"; cat "$W/env.out"; return 1; }
  [ ! -e /tmp/x ] || { echo "ejecutó la línea como shell"; return 1; }
}

case_accepts_valid_env_line() {
  env_firewall
  key="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
  printf 'DEPLOY_SSH_PUBLIC_KEY=%s\nADMIN_USER=ubuntu\n' "$key" >"$W/host-setup.env"
  export LV_ENV_FILE="$W/host-setup.env"
  load || return 1
  read_env
  [ "$DEPLOY_SSH_PUBLIC_KEY" = "$key" ] && [ "$ADMIN_USER" = ubuntu ]
}

# --- Ejecución --------------------------------------------------------------------------------------------------
run_case bash_n case_bash_n
run_case firewall_adds_rules_before_reject case_firewall_adds_rules_before_reject
run_case firewall_is_idempotent case_firewall_is_idempotent
run_case firewall_edits_file_with_foreign_chains case_firewall_edits_file_with_foreign_chains
run_case no_save_with_foreign_chains case_no_save_with_foreign_chains
run_case fails_without_reject case_fails_without_reject
run_case rejects_malformed_env_line case_rejects_malformed_env_line
run_case accepts_valid_env_line case_accepts_valid_env_line

printf 'casos: %s, fallos: %s\n' "$total" "$failed"
[ "$failed" -eq 0 ]
