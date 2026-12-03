#!/usr/bin/env bash
# Dentro de un contenedor ubuntu:24.04 (lo lanza check-host-remote.test.sh), con el repositorio en /repo (solo lectura).
# Tarea 2.7 de `staging-host-iac`: el script remoto de `--phase host` corre con `bash -s` sin errores de sintaxis e
# imprime todas sus claves CLAVE=valor; y `check-host.sh --phase host --ssh …` con un `ssh` falso (que ejecuta el
# remoto en local) produce las filas P2-P10, H4 y H7 y marca las reglas de corte.
set -u
S=/repo/infra/staging/check-host.sh
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

sed -n "/<<'EOF_REMOTE_HOST'/,/^EOF_REMOTE_HOST$/p" "$S" | sed '1d;$d' >/tmp/remote.sh
[ -s /tmp/remote.sh ] || { echo "FAIL no encuentro el script remoto"; exit 1; }
bash -n /tmp/remote.sh && ok remote_script_syntax || bad remote_script_syntax

bash -s -- /srv/linkvault-staging </tmp/remote.sh >/tmp/remote.out 2>/tmp/remote.err
rc=$?
[ "$rc" -eq 0 ] && ok remote_script_runs || { bad remote_script_runs; cat /tmp/remote.err; }
! grep -qiE 'syntax error|unexpected|bad substitution' /tmp/remote.err && ok remote_script_no_syntax_errors || { bad remote_script_no_syntax_errors; cat /tmp/remote.err; }
missing=''
for k in ARCH NPROC MEMKB CI_STATUS CI_ERRORS DOCKER COMPOSE BUILDX DEPLOY_GROUPS DEPLOY_SHELL SSHD_FIRST SSHD_LINES \
  ACTIVE_fail2ban ENABLED_fail2ban ACTIVE_unattended_upgrades ENABLED_unattended_upgrades \
  ACTIVE_linkvault_metadata_guard_service ENABLED_linkvault_metadata_guard_service \
  ACTIVE_linkvault_metadata_guard_timer ENABLED_linkvault_metadata_guard_timer RECHECK_FAILED TZ DIR_OWNER SETUP_SHA LISTEN META_HOST; do
  grep -q "^$k=" /tmp/remote.out || missing="$missing $k"
done
[ -z "$missing" ] && ok remote_script_prints_all_keys || { bad "remote_script_prints_all_keys (faltan:$missing)"; }
! grep -qE '\bsudo\b' /tmp/remote.sh && ok remote_script_has_no_sudo || bad remote_script_has_no_sudo

# ssh falso: descarta las opciones hasta `--`, el destino, y ejecuta el comando en local.
mkdir -p /tmp/fake
cat >/tmp/fake/ssh <<'XEOF'
#!/usr/bin/env bash
while [ "$1" != "--" ]; do shift; done; shift; shift
exec "$@"
XEOF
chmod +x /tmp/fake/ssh
PATH=/tmp/fake:$PATH bash "$S" --ip 192.0.2.1 --ssh deploy@192.0.2.1 --phase host --skip-ports --setup-sha "$(printf 'a%.0s' $(seq 64))" >/tmp/rows.out 2>&1
for id in H1 P2 P3 P4 P5 P6 P7 P8 P9 P10 H4 H7; do grep -q "^| $id " /tmp/rows.out && ok "row_$id" || { bad "row_$id"; }; done
for id in P3 P6 P7; do grep "^| $id " /tmp/rows.out | grep -q 'regla de corte' && ok "cut_$id" || bad "cut_$id"; done
grep -q '^| P10 .*| FALLO' /tmp/rows.out && ok p10_fails_with_other_sha || bad p10_fails_with_other_sha
real=$(sha256sum /repo/infra/staging/terraform/host-setup.sh | cut -d' ' -f1)
PATH=/tmp/fake:$PATH bash "$S" --ip 192.0.2.1 --ssh deploy@192.0.2.1 --phase host --skip-ports --setup-sha "$real" >/tmp/rows2.out 2>&1
# En el contenedor no está instalado el script, así que con el sha real también falla; con el instalado, coincide:
cp /repo/infra/staging/terraform/host-setup.sh /usr/local/sbin/linkvault-host-setup.sh
PATH=/tmp/fake:$PATH bash "$S" --ip 192.0.2.1 --ssh deploy@192.0.2.1 --phase host --skip-ports --setup-sha "$real" >/tmp/rows3.out 2>&1
grep -q '^| P10 .*| OK' /tmp/rows3.out && ok p10_ok_with_matching_sha || { bad p10_ok_with_matching_sha; grep '^| P10' /tmp/rows3.out; }
PATH=/tmp/fake:$PATH bash "$S" --ip 192.0.2.1 --ssh deploy@192.0.2.1 --phase host --skip-ports >/tmp/rows4.out 2>&1
grep -q '^| P10 .*| OK' /tmp/rows4.out && ok p10_default_is_working_tree_script || { bad p10_default_is_working_tree_script; grep '^| P10' /tmp/rows4.out; }
echo "fallos: $fail"
[ "$fail" -eq 0 ]
