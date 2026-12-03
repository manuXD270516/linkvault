#!/usr/bin/env bash
# ===================================================================================================================
# Casos de `tf.sh` (tarea 2.3 de `staging-host-iac`, design D6). Corre en el equipo del operador (Git Bash, Linux o
# macOS) con un `terraform` FALSO en el PATH que solo registra sus argumentos: no hay Terraform real, ni red, ni nube.
# Copia `tf.sh` a un directorio de prueba fuera de cualquier work tree de git, con su `.terraform-version`.
#
# Uso: bash infra/staging/terraform/script-tests/tf.test.sh      (sale 0 si todos los casos dan el código esperado)
# ===================================================================================================================
set -u

here="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
tf_src="$here/../tf.sh"
repo_root="$(cd "$here/../../../.." && pwd -P)"
W="$(mktemp -d)"; if command -v cygpath >/dev/null 2>&1; then W="$(cygpath -m "$W")"; fi
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/tfdir" "$W/bin" "$W/state"
cp "$tf_src" "$W/tfdir/tf.sh"
echo "1.99.0" >"$W/tfdir/.terraform-version"

# Terraform falso: registra los argumentos; la versión, el código de fmt y el de test salen del entorno.
cat >"$W/bin/terraform" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_LOG"
case "$*" in
  *" version"*|"version"*) echo "Terraform v${FAKE_TF_VERSION:-1.99.0}"; exit 0 ;;
  *" fmt "*) exit "${FAKE_FMT_RC:-0}" ;;
  *" test"*) exit "${FAKE_TEST_RC:-0}" ;;
  *" show -json"*) echo '{"fake":true}'; exit 0 ;;
  *" plan "*)
    for a in "$@"; do case "$a" in -out=*) echo "plan" >"${a#-out=}" ;; esac; done
    exit 0 ;;
esac
exit 0
EOF
chmod +x "$W/bin/terraform"
# plan-check falso: registra sus argumentos y sale con FAKE_PLAN_CHECK_RC.
cat >"$W/plan-check-fake.mjs" <<'EOF'
import { appendFileSync } from "node:fs";
appendFileSync(process.env.FAKE_LOG, "PLAN-CHECK " + process.argv.slice(2).slice(1).join(" ") + "\n");
process.exit(Number(process.env.FAKE_PLAN_CHECK_RC ?? 0));
EOF

total=0
failed=0
LOG="$W/log"
to_msys() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else echo "$1"; fi; }
tf() { # args… → ejecuta tf.sh de prueba; $LV_TF_STATE, FAKE_* vienen del entorno del caso
  PATH="$(to_msys "$W")/bin:$PATH" FAKE_LOG="$LOG" LV_TF_TEST_PLAN_CHECK="$W/plan-check-fake.mjs" bash "$W/tfdir/tf.sh" "$@" >"$W/out" 2>&1
}
expect() { # nombre código-esperado código-real [detalle]
  total=$((total + 1))
  if [ "$2" = "$3" ]; then printf 'ok   %s\n' "$1"
  else printf 'FAIL %s (esperado %s, real %s)\n' "$1" "$2" "$3"; sed 's/^/     | /' "$W/out"; failed=$((failed + 1)); fi
}
called() { grep -q -- "$1" "$LOG"; }   # ¿el terraform falso recibió esto?
reset() { : >"$LOG"; unset FAKE_TF_VERSION FAKE_FMT_RC FAKE_TEST_RC FAKE_PLAN_CHECK_RC; rm -f "$W/state"/*; }
to_win() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
to_msys() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else echo "$1"; fi; }
no_plan_call() { ! grep -qE '(^| )plan( |$)' "$LOG" && ! grep -qE '(^| )apply( |$)' "$LOG"; }

# Positivo: con el estado fuera de todo work tree y todo en orden, `plan` corre check, init, plan, show y plan-check.
reset; export LV_TF_STATE="$W/state/staging.tfstate"
tf plan; rc=$?
if [ "$rc" = 0 ] && called 'plan ' && called 'PLAN-CHECK'; then expect plan_goes_through_when_everything_is_fine 0 0
else expect plan_goes_through_when_everything_is_fine 0 "$rc"; fi

# --- refuses_state_inside_repo_windows_path (C:\…) -----------------------------------------------------------------
reset; export LV_TF_STATE="$(to_win "$repo_root")\\estado\\staging.tfstate"
tf plan; rc=$?
if no_plan_call; then expect refuses_state_inside_repo_windows_path 2 "$rc"; else expect refuses_state_inside_repo_windows_path 2 "llamó a terraform plan"; fi

# --- refuses_state_inside_repo_msys_path (/c/…) --------------------------------------------------------------------
reset; export LV_TF_STATE="$(to_msys "$repo_root")/estado/staging.tfstate"
tf plan; rc=$?
if no_plan_call; then expect refuses_state_inside_repo_msys_path 2 "$rc"; else expect refuses_state_inside_repo_msys_path 2 "llamó a terraform plan"; fi

# --- refuses_state_inside_main_checkout (el checkout principal es otro work tree) --------------------------------
main_checkout="$(git -C "$repo_root" worktree list --porcelain | sed -n 's/^worktree //p' | head -1)"
reset; export LV_TF_STATE="$main_checkout/estado-que-no-existe/staging.tfstate"
tf plan; rc=$?
if no_plan_call; then expect refuses_state_inside_main_checkout 2 "$rc"; else expect refuses_state_inside_main_checkout 2 "llamó a terraform plan"; fi

# --- refuses_unconfigured_state -------------------------------------------------------------------------------------
reset; unset LV_TF_STATE
tf plan; rc=$?
if no_plan_call; then expect refuses_unconfigured_state 2 "$rc"; else expect refuses_unconfigured_state 2 "llamó a terraform plan"; fi
tf apply; rc=$?
if no_plan_call; then expect refuses_unconfigured_state_on_apply 2 "$rc"; else expect refuses_unconfigured_state_on_apply 2 "llamó a terraform apply"; fi

# --- refuses_wrong_terraform_version ---------------------------------------------------------------------------------
reset; export LV_TF_STATE="$W/state/staging.tfstate" FAKE_TF_VERSION=1.98.0
tf plan; rc=$?
if no_plan_call; then expect refuses_wrong_terraform_version 2 "$rc"; else expect refuses_wrong_terraform_version 2 "llamó a terraform plan"; fi
unset FAKE_TF_VERSION

# --- plan_refuses_when_check_fails (fmt falla → ni init del backend ni plan) --------------------------------------
reset; export LV_TF_STATE="$W/state/staging.tfstate" FAKE_FMT_RC=3
tf plan; rc=$?
if no_plan_call && ! called 'backend-config'; then expect plan_refuses_when_check_fails 1 "$rc"; else expect plan_refuses_when_check_fails 1 "siguió tras fallar fmt"; fi
unset FAKE_FMT_RC

# --- refresh_only_plan_goes_through_plan_check ---------------------------------------------------------------------
reset; export LV_TF_STATE="$W/state/staging.tfstate"
tf plan --refresh-only; rc=$?
if [ "$rc" = 0 ] && called '-refresh-only' && grep -q 'PLAN-CHECK .*--refresh-only' "$LOG"; then expect refresh_only_plan_goes_through_plan_check 0 0
else expect refresh_only_plan_goes_through_plan_check 0 "$rc sin plan-check --refresh-only"; fi

# --- check_runs_fmt_validate_test ---------------------------------------------------------------------------------
reset; unset LV_TF_STATE
tf check; rc=$?
if [ "$rc" = 0 ] && called 'fmt -check -recursive' && called 'init -backend=false -lockfile=readonly' && called 'validate' && called ' test'; then
  expect check_runs_fmt_validate_test 0 0
else expect check_runs_fmt_validate_test 0 "$rc o falta un comando"; fi

# --- extras: apply solo de un plan comprobado, con las mismas opciones --------------------------------------------
reset; export LV_TF_STATE="$W/state/staging.tfstate"
tf apply; rc=$?
if no_plan_call; then expect apply_refuses_without_a_checked_plan 2 "$rc"; else expect apply_refuses_without_a_checked_plan 2 "aplicó sin plan"; fi

reset; tf plan >/dev/null 2>&1; : >"$LOG"
tf apply; rc=$?
if [ "$rc" = 0 ] && called 'apply ' && grep -q 'PLAN-CHECK' "$LOG"; then expect apply_runs_plan_check_and_applies_saved_plan 0 0
else expect apply_runs_plan_check_and_applies_saved_plan 0 "$rc"; fi

reset; tf plan --rebuild >/dev/null 2>&1; : >"$LOG"
tf apply; rc=$?   # planificado con --rebuild y aplicado sin él: se niega
if no_plan_call; then expect apply_refuses_different_options 2 "$rc"; else expect apply_refuses_different_options 2 "aplicó con otras opciones"; fi

reset; tf plan >/dev/null 2>&1; echo tampered >>"$W/state/staging.tfplan"; : >"$LOG"
tf apply; rc=$?
if no_plan_call; then expect apply_refuses_modified_plan 2 "$rc"; else expect apply_refuses_modified_plan 2 "aplicó un plan modificado"; fi

reset; tf plan >/dev/null 2>&1; : >"$LOG"; export FAKE_PLAN_CHECK_RC=1
tf apply; rc=$?
if no_plan_call; then expect apply_refuses_when_plan_check_fails 1 "$rc"; else expect apply_refuses_when_plan_check_fails 1 "aplicó con plan-check en rojo"; fi
unset FAKE_PLAN_CHECK_RC

printf 'casos: %s, fallos: %s\n' "$total" "$failed"
[ "$failed" -eq 0 ]
