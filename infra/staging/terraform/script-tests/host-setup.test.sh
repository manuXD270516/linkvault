#!/usr/bin/env bash
# ===================================================================================================================
# Lanza los casos de `host-setup.sh` en un contenedor `ubuntu:24.04` desechable (tareas 2.1 y 2.2 de
# `staging-host-iac`). Necesita `docker` y una imagen con `iptables`, `netfilter-persistent`, `openssh-server`,
# `systemd`, `cloud-init` y `node`; por defecto `lv-hostsetup-test:tmp`, que se construye así y se borra al terminar
# (`docker rmi`):
#
#   docker build -t lv-hostsetup-test:tmp - <<'EOF'
#   FROM ubuntu:24.04
#   ENV DEBIAN_FRONTEND=noninteractive
#   RUN apt-get update && apt-get install -y --no-install-recommends iptables netfilter-persistent \
#       openssh-server openssh-client systemd cloud-init curl ca-certificates nodejs netcat-openbsd iproute2
#   EOF
#
# Uso: bash infra/staging/terraform/script-tests/host-setup.test.sh [imagen]
# No toca ningún contenedor ni proyecto de Compose ajenos: `docker run --rm` con un nombre propio.
# ===================================================================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

image="${1:-lv-hostsetup-test:tmp}"
here="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
root="$(cd "$here/../../../.." && pwd -P)"
# Git Bash: el montaje necesita la ruta de Windows.
if command -v cygpath >/dev/null 2>&1; then root="$(cygpath -m "$root")"; fi

docker run --rm --name "lv-host-setup-test-$$" --cap-add NET_ADMIN \
  -v "$root:/repo:ro" "$image" bash /repo/infra/staging/terraform/script-tests/host-setup.container-test.sh
