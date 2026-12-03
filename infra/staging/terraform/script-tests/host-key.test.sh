#!/usr/bin/env bash
# ===================================================================================================================
# Casos de `infra/staging/host-key.sh` (tarea 2.5 de `staging-host-iac`, design D5) con historiales de consola
# sintéticos y claves generadas en el momento con `ssh-keygen` (ninguna clave real, nada de red ni de nube).
# Uso: bash infra/staging/terraform/script-tests/host-key.test.sh      (sale 0 si todos los casos dan lo esperado)
# ===================================================================================================================
set -u
here="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
script="$here/../../host-key.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
total=0; failed=0

for i in 1 2; do ssh-keygen -q -t ed25519 -N '' -C "root@synthetic-$i" -f "$W/k$i" >/dev/null; done
key1="$(cut -d' ' -f1,2 "$W/k1.pub")"; key2="$(cut -d' ' -f1,2 "$W/k2.pub")"
fp1="$(ssh-keygen -lf "$W/k1.pub" | cut -d' ' -f2)"

OKM='LINKVAULT-HOST-SETUP-OK sha256=0123456789abcdef'
block() { # clave… → bloque de claves del host como lo imprime cloud-init
  echo '-----BEGIN SSH HOST KEY KEYS-----'
  for k in "$@"; do echo "$k root@synthetic"; done
  echo '-----END SSH HOST KEY KEYS-----'
}
hist() { # fichero líneas…
  local f="$1"; shift; printf '%s\r\n' "$@" >"$f"   # con CRLF, como lo copia la consola web
}
run() { bash "$script" --from-file "$1" >"$W/out" 2>"$W/err"; }
expect() { # nombre código-esperado código-real [texto en stdout+stderr]
  total=$((total + 1))
  local ok=1
  [ "$2" = "$3" ] || ok=0
  if [ -n "${4:-}" ] && ! cat "$W/out" "$W/err" | grep -q -- "$4"; then ok=0; fi
  if [ "$ok" = 1 ]; then echo "ok   $1"; else echo "FAIL $1 (código $3, esperado $2; texto esperado: ${4:-—})"; sed 's/^/     | /' "$W/out" "$W/err"; failed=$((failed + 1)); fi
}

hist "$W/h1" 'cloud-init: arranque' "$(block "$key1")"
run "$W/h1"; expect fails_without_setup_marker 1 $? 'LINKVAULT-HOST-SETUP-OK'

hist "$W/h2" 'LINKVAULT-HOST-SETUP-FAILED step=8' "$(block "$key1")"
run "$W/h2"; expect fails_with_setup_error 1 $? 'step=8'

hist "$W/h3" "$OKM" "$(block "$key1")" 'LINKVAULT-HOST-SETUP-FAILED step=3'
run "$W/h3"; expect fails_with_failed_marker_after_ok 1 $? 'step=3'

hist "$W/h4" "$OKM" "$(block "$key1" "$key2")"
run "$W/h4"; expect fails_with_two_ed25519_lines 1 $? 'ssh-ed25519'

hist "$W/h5" "$OKM" 'sin bloque de claves'
run "$W/h5"; expect fails_without_host_key_block 1 $? 'BEGIN SSH HOST KEY KEYS'

hist "$W/h6" "$OKM" 'Failed run of stage modules-final' "$(block "$key1")"
run "$W/h6"; expect fails_with_cloud_init_error_after_ok 1 $? 'cloud-init'

hist "$W/h7" "$OKM" "$(block "$key1")"
run "$W/h7"; rc=$?
if [ "$rc" = 0 ] && [ "$(sed -n 1p "$W/out")" = "$key1" ] && [ "$(sed -n 2p "$W/out")" = "$fp1" ] && [ "$(wc -l <"$W/out")" -eq 2 ]; then
  expect prints_key_and_fingerprint_with_one_line 0 0
else expect prints_key_and_fingerprint_with_one_line 0 "$rc con otra salida"; fi

hist "$W/h8" 'LINKVAULT-HOST-SETUP-FAILED step=5' "$OKM" "$(block "$key1")"
run "$W/h8"; expect accepts_ok_after_an_earlier_failed_run 0 $?

bash "$script" >"$W/out" 2>"$W/err"; expect fails_without_arguments 2 $?
bash "$script" --from-file "$W/no-existe" >"$W/out" 2>"$W/err"; expect fails_with_missing_file 2 $?
bash "$script" --instance "no-es-un-ocid" >"$W/out" 2>"$W/err"; expect rejects_bad_instance_id 2 $? 'ocid1'

# El script no espera ni reintenta: sin bucles de espera, `sleep`, `until` ni reintentos.
node -e '
  const t=require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter(l=>!l.trim().startsWith("#")).join("\n");
  const bad=/\b(sleep|until|retry|retries|reintent)/i.test(t)||/\bwhile\b(?!\s+\[\s+\$#)/.test(t);
  process.exit(bad?1:0)' "$script"; expect has_no_wait_loops_or_retries 0 $?

echo "casos: $total, fallos: $failed"
[ "$failed" -eq 0 ]
