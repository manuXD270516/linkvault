#!/usr/bin/env bash
# ===================================================================================================================
# tf.sh: la única forma documentada de ejecutar Terraform sobre el host de staging (change `staging-host-iac`,
# design D6 y D9; ADR-073). Ningún agente ni workflow lo usa contra la cuenta: `plan` y `apply` los lanza el owner.
#
# Uso:
#   tf.sh check                                         fmt -check, init -backend=false, validate y test (sin credenciales)
#   tf.sh plan [--refresh-only] [--rebuild] [--allow-delete <dirección>]...
#   tf.sh apply [--rebuild] [--allow-delete <dirección>]...      aplica SOLO el plan guardado que pasó plan-check.mjs
#
# Entorno:
#   LV_TF_STATE   ruta del fichero de estado (p. ej. .../staging.tfstate), FUERA de todo work tree de git. Sin ella,
#                 `plan` y `apply` se niegan. El plan se guarda al lado: <estado sin .tfstate>.tfplan.
#
# Se niega (código 2, sin llamar a `terraform plan` ni `apply`) si: la ruta del estado no está configurada o, normalizada
# con `cygpath -m` (así `C:\…`, `C:/…` y `/c/…` dan lo mismo), cae dentro de cualquier work tree de git (este
# repositorio, el checkout principal u otro worktree); o la versión de `terraform` no es la de `.terraform-version`.
# `plan` ejecuta `check` antes y se niega (código 1) si falla. No reintenta nada: un `apply` es un intento (D7).
# Códigos: 0 bien; 1 una comprobación falló (check, terraform, plan-check); 2 negativa por una guardia o por uso.
# ===================================================================================================================
set -uo pipefail
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

here="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
# Solo para los casos de prueba (script-tests/tf.test.sh): un comprobador falso. En el uso real no se define.
PLAN_CHECK="${LV_TF_TEST_PLAN_CHECK:-$here/plan-check.mjs}"

refuse() { printf 'tf.sh: %s\n' "$*" >&2; exit 2; }
usage() { sed -n '2,/^# =====/p' "${BASH_SOURCE[0]}" | sed -n '3,15p' | sed 's/^# \{0,1\}//'; exit 2; }

native() { # ruta → forma normalizada (C:/… en Git Bash)
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else realpath -m "$1"; fi
}
here_native="$(native "$here")"
tfm() { terraform -chdir="$here_native" "$@"; }

# --- Guardias -------------------------------------------------------------------------------------------------------
STATE='' PLAN=''
guard_state() {
  [ -n "${LV_TF_STATE:-}" ] || refuse "falta LV_TF_STATE: la ruta del estado (fuera de todo repositorio, ver README)"
  STATE="$(native "$LV_TF_STATE")"
  local d top
  d="$(dirname "$STATE")"
  while [ ! -d "$d" ] && [ "$d" != "$(dirname "$d")" ]; do d="$(dirname "$d")"; done
  top="$(git -c safe.directory='*' -C "$d" rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -n "$top" ] || [ "$(git -c safe.directory='*' -C "$d" rev-parse --is-inside-git-dir 2>/dev/null || true)" = true ]; then
    refuse "la ruta del estado ($STATE) está dentro de un work tree de git: el estado tiene que vivir fuera de todo repositorio"
  fi
  case "$STATE" in *.tfstate) PLAN="${STATE%.tfstate}.tfplan" ;; *) PLAN="$STATE.tfplan" ;; esac
}
guard_version() {
  command -v terraform >/dev/null 2>&1 || refuse "no encuentro terraform en el PATH"
  local want got
  want="$(tr -d ' \r\n' <"$here/.terraform-version" 2>/dev/null || true)"
  [ -n "$want" ] || refuse "falta .terraform-version"
  got="$(terraform version 2>/dev/null | sed -n '1s/^Terraform v//p' | tr -d '\r')"
  [ "$got" = "$want" ] || refuse "terraform es la versión '${got:-?}' y .terraform-version pide '$want'; no ejecuto nada"
}

# --- Opciones de plan y apply ----------------------------------------------------------------------------------------
REFRESH_ONLY=0 REBUILD=0 ALLOW_DELETE=()
parse_opts() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --refresh-only) [ "$CMD" = plan ] || refuse "--refresh-only es solo de 'plan'"; REFRESH_ONLY=1; shift ;;
      --rebuild) REBUILD=1; shift ;;
      --allow-delete)
        [ -n "${2:-}" ] || refuse "--allow-delete necesita una dirección de recurso"
        [[ "$2" =~ ^[a-z0-9_]+\.[A-Za-z0-9_]+$ ]] || refuse "dirección no válida para --allow-delete: $2"
        ALLOW_DELETE+=("$2"); shift 2 ;;
      *) refuse "opción desconocida: $1" ;;
    esac
  done
}
check_flags() { # flags que se le pasan a plan-check.mjs (sin --refresh-only)
  local f=()
  [ "$REBUILD" = 1 ] && f+=(--rebuild)
  local a
  for a in "${ALLOW_DELETE[@]+"${ALLOW_DELETE[@]}"}"; do f+=(--allow-delete "$a"); done
  printf '%s\n' "${f[@]+"${f[@]}"}"
}
opts_canonical() { # misma forma en plan y apply, para comparar
  { [ "$REBUILD" = 1 ] && echo rebuild
    local a; for a in "${ALLOW_DELETE[@]+"${ALLOW_DELETE[@]}"}"; do echo "allow-delete=$a"; done; } | sort | tr '\n' ' '
}

run_plan_check() { # $1 = plan.json
  local flags=() ; mapfile -t flags < <(check_flags)
  [ "$REFRESH_ONLY" = 1 ] && flags+=(--refresh-only)
  node "$(native "$PLAN_CHECK")" "$(native "$1")" "${flags[@]+"${flags[@]}"}"
}

# --- Órdenes --------------------------------------------------------------------------------------------------------
cmd_check() {
  guard_version
  echo "tf.sh check: fmt -check -recursive"; tfm fmt -check -recursive || { echo "tf.sh: fmt falló" >&2; return 1; }
  echo "tf.sh check: init -backend=false"; tfm init -backend=false -lockfile=readonly -input=false || { echo "tf.sh: init falló" >&2; return 1; }
  echo "tf.sh check: validate"; tfm validate || { echo "tf.sh: validate falló" >&2; return 1; }
  echo "tf.sh check: test"; tfm test || { echo "tf.sh: test falló" >&2; return 1; }
  echo "tf.sh check: OK"
}

cmd_plan() {
  guard_state; guard_version
  cmd_check || { echo "tf.sh: plan se niega porque check falló" >&2; exit 1; }
  rm -f "$PLAN" "$PLAN.json" "$PLAN.opts" "$PLAN.sha256"
  tfm init -input=false -reconfigure -lockfile=readonly -backend-config="path=$STATE" || exit 1
  local extra=(); [ "$REFRESH_ONLY" = 1 ] && extra=(-refresh-only)
  tfm plan -input=false -out="$PLAN" "${extra[@]+"${extra[@]}"}" || exit 1
  tfm show -json "$PLAN" >"$PLAN.json" || exit 1
  run_plan_check "$PLAN.json" || { echo "tf.sh: plan-check.mjs rechazó el plan; no se podrá aplicar" >&2; exit 1; }
  printf '%s|refresh=%s\n' "$(opts_canonical)" "$REFRESH_ONLY" >"$PLAN.opts"
  sha256sum "$PLAN" | cut -d' ' -f1 >"$PLAN.sha256"
  echo "tf.sh plan: plan guardado y comprobado. Revisalo y, si está bien, 'tf.sh apply' con las mismas opciones."
}

cmd_apply() {
  guard_state; guard_version
  [ -f "$PLAN" ] && [ -f "$PLAN.opts" ] && [ -f "$PLAN.sha256" ] \
    || refuse "no hay un plan guardado que haya pasado plan-check.mjs: corré 'tf.sh plan' primero"
  [ "$(sha256sum "$PLAN" | cut -d' ' -f1)" = "$(cat "$PLAN.sha256")" ] \
    || refuse "el plan guardado cambió desde que pasó plan-check.mjs: volvé a planificar"
  local stored got
  stored="$(cat "$PLAN.opts")"
  got="$(opts_canonical)|refresh=${stored##*refresh=}"
  [ "$stored" = "$got" ] || refuse "opciones distintas de las del plan (plan: '${stored%%|*}', apply: '${got%%|*}'): planificá otra vez con las opciones que querés"
  REFRESH_ONLY="${stored##*refresh=}"
  tfm show -json "$PLAN" >"$PLAN.json" || exit 1
  run_plan_check "$PLAN.json" || { echo "tf.sh: plan-check.mjs rechazó el plan; no aplico" >&2; exit 1; }
  local rc=0
  tfm apply -input=false "$PLAN" || rc=$?
  rm -f "$PLAN" "$PLAN.json" "$PLAN.opts" "$PLAN.sha256"   # un plan se usa una vez, salga como salga
  exit "$rc"
}

[ $# -ge 1 ] || usage
CMD="$1"; shift
case "$CMD" in
  check) [ $# -eq 0 ] || refuse "check no admite opciones"; cmd_check || exit 1 ;;
  plan) parse_opts "$@"; cmd_plan ;;
  apply) parse_opts "$@"; cmd_apply ;;
  -h | --help) usage ;;
  *) refuse "orden desconocida: $CMD (check, plan o apply)" ;;
esac
