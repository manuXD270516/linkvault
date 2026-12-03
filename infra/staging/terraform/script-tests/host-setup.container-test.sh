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

# --- Casos 2.2 --------------------------------------------------------------------------------------------------
GOODKEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
stub_steps() { # deja solo main, el trap y la marca; los pasos pesados no hacen nada
  step_timezone() { :; }; step_update() { :; }; step_firewall() { :; }; step_docker() { :; }
  step_fail2ban() { :; }; step_unattended() { :; }; step_deploy_user() { :; }; step_sshd() { :; }
  step_deploy_dir() { :; }; step_metadata_guard() { :; }
}
env_main() {
  env_firewall
  printf 'DEPLOY_SSH_PUBLIC_KEY=%s\nADMIN_USER=ubuntu\n' "$GOODKEY" >"$W/host-setup.env"
  export LV_ENV_FILE="$W/host-setup.env" LV_INSTALL_PATH="$W/installed.sh"
}

case_units_verify() {
  load || return 1
  write_guard_units "$W/units"
  # Unidades de las que dependen, para que verify no falle por ausentes.
  for u in docker netfilter-persistent; do printf '[Service]\nExecStart=/bin/true\n' >"$W/units/$u.service"; done
  ( cd "$W/units" && systemd-analyze verify ./linkvault-metadata-guard.service ./linkvault-metadata-guard-recheck.service ./linkvault-metadata-guard.timer ) >"$W/verify.out" 2>&1
  vrc=$?
  [ "$vrc" -eq 0 ] || { echo "systemd-analyze verify salió $vrc"; cat "$W/verify.out"; return 1; }
  node -e '
    const f=require("fs"),d=process.argv[1];
    const t=f.readFileSync(d+"/linkvault-metadata-guard.timer","utf8");
    const g=f.readFileSync(d+"/linkvault-metadata-guard.service","utf8");
    const r=f.readFileSync(d+"/linkvault-metadata-guard-recheck.service","utf8");
    const ok = /^Unit=linkvault-metadata-guard-recheck\.service$/m.test(t) && /OnUnitActiveSec=5min/.test(t)
      && /^RemainAfterExit=yes$/m.test(g) && !/RemainAfterExit/.test(r) && /^Requisite=docker\.service$/m.test(r)
      && /^After=docker\.service netfilter-persistent\.service$/m.test(g);
    process.exit(ok?0:1)' "$W/units" || { echo "las unidades no tienen la forma de N5"; return 1; }
}

case_installs_itself() {
  env_main
  mkdir -p "$W/other"; cp "$SCRIPT" "$W/other/hs.sh"
  ( source "$W/other/hs.sh"; stub_steps; main ) >"$W/main.out" 2>&1 || { cat "$W/main.out"; return 1; }
  cmp "$W/other/hs.sh" "$W/installed.sh" || { echo "la copia no es idéntica"; return 1; }
  [ "$(stat -c %a "$W/installed.sh")" = 755 ] || { echo "modo distinto de 0755"; return 1; }
}

case_writes_ok_marker_last() {
  env_main
  ( source "$SCRIPT"; stub_steps; main ) >"$W/main.out" 2>&1 || { cat "$W/main.out"; return 1; }
  want=$(sha256sum "$SCRIPT" | cut -d" " -f1)
  [ "$(cat "$LV_CONSOLE")" = "LINKVAULT-HOST-SETUP-OK sha256=$want" ] || { echo "marca distinta:"; cat "$LV_CONSOLE"; return 1; }
}

case_writes_failed_marker_on_error() { # de verdad: el paso de sshd con un fichero inválido en sshd_config.d
  env_main
  mkdir -p /etc/ssh/sshd_config.d
  echo "ThisOptionDoesNotExist yes" >/etc/ssh/sshd_config.d/10-bad.conf
  rm -f /etc/ssh/sshd_config.d/01-linkvault.conf
  ( source "$SCRIPT"
    step_timezone() { :; }; step_update() { :; }; step_firewall() { :; }; step_docker() { :; }; step_fail2ban() { :; }
    step_unattended() { :; }; step_deploy_user() { :; }; step_deploy_dir() { :; }; step_metadata_guard() { :; }
    main ) >"$W/main.out" 2>&1
  rc=$?
  rm -f /etc/ssh/sshd_config.d/10-bad.conf /etc/ssh/sshd_config.d/01-linkvault.conf
  [ "$rc" -ne 0 ] || { echo "no falló"; return 1; }
  grep -q "sshd -t rechaza" "$W/main.out" || { echo "no falló por sshd -t"; cat "$W/main.out"; return 1; }
  grep -qx "LINKVAULT-HOST-SETUP-FAILED step=8" "$LV_CONSOLE" || { echo "consola:"; cat "$LV_CONSOLE"; cat "$W/main.out"; return 1; }
  ! grep -q "LINKVAULT-HOST-SETUP-OK" "$LV_CONSOLE" || { echo "escribió OK"; return 1; }
}

case_writes_failed_marker_on_set_e_failure() { # un comando que falla sin die: lo recoge el trap ERR heredado
  env_main
  ( source "$SCRIPT"; stub_steps; step_update() { false; }; main ) >"$W/main.out" 2>&1
  rc=$?
  [ "$rc" -ne 0 ] || { echo "no falló"; return 1; }
  grep -qx "LINKVAULT-HOST-SETUP-FAILED step=2" "$LV_CONSOLE" && ! grep -q "LINKVAULT-HOST-SETUP-OK" "$LV_CONSOLE"
}

case_no_reload_restart_of_netfilter_persistent() {
  node -e '
    const t=require("fs").readFileSync(process.argv[1],"utf8");
    const bad=/netfilter-persistent\s+(reload|restart|flush)|systemctl\s+(reload|restart)\s+netfilter-persistent/.test(t);
    process.exit(bad?1:0)' "$SCRIPT"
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
run_case units_verify case_units_verify
run_case installs_itself case_installs_itself
run_case writes_ok_marker_last case_writes_ok_marker_last
run_case writes_failed_marker_on_error case_writes_failed_marker_on_error
run_case writes_failed_marker_on_set_e_failure case_writes_failed_marker_on_set_e_failure
run_case no_reload_restart_of_netfilter_persistent case_no_reload_restart_of_netfilter_persistent

printf 'casos: %s, fallos: %s\n' "$total" "$failed"
[ "$failed" -eq 0 ]
