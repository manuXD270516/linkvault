#!/usr/bin/env bash
# Lanza check-host-remote.container-test.sh en un contenedor desechable (tarea 2.7 de `staging-host-iac`).
# Uso: bash infra/staging/terraform/script-tests/check-host-remote.test.sh [imagen]
set -euo pipefail
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
image="${1:-lv-hostsetup-test:tmp}"
here="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
root="$(cd "$here/../../../.." && pwd -P)"
if command -v cygpath >/dev/null 2>&1; then root="$(cygpath -m "$root")"; fi
docker run --rm --name "lv-check-host-remote-$$" -v "$root:/repo:ro" "$image" bash /repo/infra/staging/terraform/script-tests/check-host-remote.container-test.sh
