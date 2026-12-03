#!/usr/bin/env bash
# ===================================================================================================================
# Preparación del host de staging (change `staging-host-iac`, design D4; ADR-073).
# ===================================================================================================================
# Lo entrega cloud-init en base64 (sin pasar por `templatefile`) y lo ejecuta en el primer arranque; también se
# reejecuta a mano en un host vivo (`scp` + `sudo bash`, D8). Cada paso comprueba antes de cambiar, así que se puede
# repetir. Lee sus valores públicos de /etc/linkvault/host-setup.env **línea a línea, sin `source`**: un valor
# malformado se rechaza, nunca se ejecuta como shell.
#
# Orden de `main` (vigilado por el guardia del repositorio, tarea 4.3): el cortafuegos va antes de Docker y de fail2ban
# porque ambos añaden cadenas a iptables que NO deben quedar guardadas en /etc/iptables/rules.v4.
#
# Marcas en la consola (el historial de consola de Oracle las muestra; `host-key.sh` las exige):
#   LINKVAULT-HOST-SETUP-OK sha256=<sha del script>   solo si todo terminó bien; es lo último que hace `main`
#   LINKVAULT-HOST-SETUP-FAILED step=<n>              un paso falló (n = número del paso de D4)
#
# Las variables LV_* permiten ejecutar los casos de prueba (script-tests/) sobre rutas de prueba; en el host no se
# definen y rigen los valores por defecto.
# ===================================================================================================================
set -Eeuo pipefail

: "${LV_INSTALL_PATH:=/usr/local/sbin/linkvault-host-setup.sh}"
: "${LV_ENV_FILE:=/etc/linkvault/host-setup.env}"
: "${LV_CONSOLE:=/dev/console}"
: "${LV_RULES_V4:=/etc/iptables/rules.v4}"
: "${LV_SSHD_DROPIN:=/etc/ssh/sshd_config.d/01-linkvault.conf}"
: "${LV_UNIT_DIR:=/etc/systemd/system}"
: "${LV_DEPLOY_DIR:=/srv/linkvault-staging}"

STEP=0
FAILED_MARKED=0
ADMIN_USER=ubuntu
DEPLOY_SSH_PUBLIC_KEY=''
APT=(apt-get -o DPkg::Lock::Timeout=600 -y)

log() { printf '[linkvault-host-setup] paso %s: %s\n' "$STEP" "$*" >&2; }

mark_failed() {
  if [ "$FAILED_MARKED" = 0 ]; then
    FAILED_MARKED=1
    printf 'LINKVAULT-HOST-SETUP-FAILED step=%s\n' "$STEP" >"$LV_CONSOLE" 2>/dev/null || true
    printf 'LINKVAULT-HOST-SETUP-FAILED step=%s\n' "$STEP" >&2
  fi
}
die() { # mensaje: escribe la marca de fallo y termina
  printf '[linkvault-host-setup] ERROR en el paso %s: %s\n' "$STEP" "$*" >&2
  mark_failed
  exit 1
}
trap 'mark_failed' ERR

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "falta el comando $1 (la imagen no es la esperada)"; }

# --- Valores públicos (N8) ---------------------------------------------------------------------------------------
read_env() {
  [ -r "$LV_ENV_FILE" ] || die "no puedo leer $LV_ENV_FILE"
  local key_re='^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$' user_re='^[a-z_][a-z0-9_-]{0,31}$'
  local line key val
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '' | '#'*) continue ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    case "$key" in
      DEPLOY_SSH_PUBLIC_KEY)
        [[ "$val" =~ $key_re ]] || die "DEPLOY_SSH_PUBLIC_KEY con formato inválido (se espera 'ssh-ed25519 <base64>' sin comentario)"
        DEPLOY_SSH_PUBLIC_KEY="$val"
        ;;
      ADMIN_USER)
        [[ "$val" =~ $user_re ]] || die "ADMIN_USER con formato inválido"
        ADMIN_USER="$val"
        ;;
      *) die "clave no admitida en $LV_ENV_FILE" ;;
    esac
  done <"$LV_ENV_FILE"
  [ -n "$DEPLOY_SSH_PUBLIC_KEY" ] || die "falta DEPLOY_SSH_PUBLIC_KEY en $LV_ENV_FILE"
}

# --- Instalación propia (N1) -------------------------------------------------------------------------------------
self_install() {
  local self
  self="$(readlink -f "${BASH_SOURCE[0]}")"
  if [ "$self" != "$LV_INSTALL_PATH" ]; then
    log "me copio a $LV_INSTALL_PATH"
    install -D -m 0755 "$self" "$LV_INSTALL_PATH"
  fi
  SELF_SHA="$(sha256sum "$LV_INSTALL_PATH" | cut -d' ' -f1)"
}

# --- Paso 1: UTC -------------------------------------------------------------------------------------------------
step_timezone() {
  local cur
  cur="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
  [ -n "$cur" ] || cur="$(cat /etc/timezone 2>/dev/null || true)"
  if [ "$cur" = UTC ]; then log "zona horaria ya en UTC"; return 0; fi
  log "zona horaria a UTC"
  if ! timedatectl set-timezone UTC 2>/dev/null; then
    ln -sf /usr/share/zoneinfo/UTC /etc/localtime
    echo UTC >/etc/timezone
  fi
}

# --- Paso 2: actualización ---------------------------------------------------------------------------------------
step_update() {
  export DEBIAN_FRONTEND=noninteractive
  "${APT[@]}" update
  "${APT[@]}" -o Dpkg::Options::=--force-confold full-upgrade
}

# --- Paso 3: cortafuegos (R9, R12, N9) ---------------------------------------------------------------------------
# Posición (1-based, entre las reglas `-A INPUT`) del primer REJECT de INPUT en vivo; vacío si no hay.
live_reject_position() {
  local rules
  rules="$(iptables -S INPUT)"
  awk '/^-A INPUT /{ n++; if ($0 ~ / -j REJECT( |$)/) { print n; exit } }' <<<"$rules"
}
input_rule_args() { # puerto → argumentos de la regla de INPUT
  printf '%s\n' -p tcp -m state --state NEW --dport "$1" -j ACCEPT
}
step_firewall() {
  need_cmd iptables; need_cmd iptables-save; need_cmd iptables-restore; need_cmd netfilter-persistent
  local pos port saved foreign=0
  pos="$(live_reject_position)"
  [ -n "$pos" ] || die "INPUT no tiene una regla REJECT: la imagen no es la esperada (S10); no toco el cortafuegos"

  saved="$(iptables-save)"
  if grep -Eq '^:(DOCKER|f2b-)' <<<"$saved"; then foreign=1; fi

  if [ "$foreign" = 0 ]; then
    # Solo cadenas de la imagen: se aplica en vivo y se guarda.
    for port in 80 443; do
      mapfile -t args < <(input_rule_args "$port")
      if ! iptables -C INPUT "${args[@]}" 2>/dev/null; then
        pos="$(live_reject_position)"
        log "INPUT: acepto TCP $port antes del REJECT (posición $pos)"
        iptables -I INPUT "$pos" "${args[@]}"
      fi
    done
    log "sin cadenas ajenas: netfilter-persistent save"
    netfilter-persistent save
  else
    # Hay cadenas de Docker o de fail2ban en vivo: un `save` las dejaría en rules.v4 y un `reload` las vaciaría.
    # Se edita el fichero (idempotente), se valida y se aplica en vivo con -I.
    log "hay cadenas ajenas (DOCKER*/f2b-*): edito $LV_RULES_V4 sin save"
    [ -f "$LV_RULES_V4" ] || die "no existe $LV_RULES_V4"
    grep -Eq '^-A INPUT .*-j REJECT' "$LV_RULES_V4" || die "$LV_RULES_V4 no tiene un REJECT en INPUT"
    local tmp need80=1 need443=1
    grep -Eq '^-A INPUT .*--dport 80 .*-j ACCEPT' "$LV_RULES_V4" && need80=0
    grep -Eq '^-A INPUT .*--dport 443 .*-j ACCEPT' "$LV_RULES_V4" && need443=0
    if [ "$need80" = 1 ] || [ "$need443" = 1 ]; then
      tmp="$(mktemp)"
      awk -v n80="$need80" -v n443="$need443" '
        !done && /^-A INPUT .*-j REJECT/ {
          if (n80 == 1)  print "-A INPUT -p tcp -m state --state NEW -m tcp --dport 80 -j ACCEPT"
          if (n443 == 1) print "-A INPUT -p tcp -m state --state NEW -m tcp --dport 443 -j ACCEPT"
          done = 1
        }
        { print }' "$LV_RULES_V4" >"$tmp"
      iptables-restore --test <"$tmp" || { rm -f "$tmp"; die "el fichero de reglas editado no pasa iptables-restore --test"; }
      cat "$tmp" >"$LV_RULES_V4"
      rm -f "$tmp"
    fi
    for port in 80 443; do
      mapfile -t args < <(input_rule_args "$port")
      if ! iptables -C INPUT "${args[@]}" 2>/dev/null; then
        pos="$(live_reject_position)"
        log "INPUT en vivo: acepto TCP $port antes del REJECT (posición $pos)"
        iptables -I INPUT "$pos" "${args[@]}"
      fi
    done
  fi
}

# --- Paso 4: Docker oficial --------------------------------------------------------------------------------------
step_docker() {
  export DEBIAN_FRONTEND=noninteractive
  local pkgs=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  if dpkg -s "${pkgs[@]}" >/dev/null 2>&1; then
    log "Docker ya instalado"
  else
    "${APT[@]}" install ca-certificates curl
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    local codename
    codename="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")"
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $codename stable" \
      >/etc/apt/sources.list.d/docker.list
    "${APT[@]}" update
    "${APT[@]}" install "${pkgs[@]}"
  fi
  systemctl enable --now docker
}

# --- Paso 5: fail2ban --------------------------------------------------------------------------------------------
step_fail2ban() {
  export DEBIAN_FRONTEND=noninteractive
  dpkg -s fail2ban >/dev/null 2>&1 || "${APT[@]}" install fail2ban
  local jail=/etc/fail2ban/jail.d/linkvault-sshd.conf want
  want=$'[sshd]\nenabled = true\nmaxretry = 5\nbantime = 1h\n'
  if [ "$(cat "$jail" 2>/dev/null || true)" != "${want%$'\n'}" ]; then
    install -d -m 0755 /etc/fail2ban/jail.d
    printf '%s' "$want" >"$jail"
    systemctl enable fail2ban
    systemctl restart fail2ban
  else
    systemctl enable --now fail2ban
  fi
}

# --- Paso 6: actualizaciones automáticas -------------------------------------------------------------------------
step_unattended() {
  export DEBIAN_FRONTEND=noninteractive
  dpkg -s unattended-upgrades >/dev/null 2>&1 || "${APT[@]}" install unattended-upgrades
  local f=/etc/apt/apt.conf.d/20auto-upgrades want
  want=$'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n'
  if [ "$(cat "$f" 2>/dev/null || true)" != "${want%$'\n'}" ]; then printf '%s' "$want" >"$f"; fi
  systemctl enable --now unattended-upgrades
}

# --- Paso 7: usuario deploy --------------------------------------------------------------------------------------
step_deploy_user() {
  id deploy >/dev/null 2>&1 || useradd --create-home --shell /bin/bash deploy
  usermod --shell /bin/bash deploy
  getent group docker >/dev/null 2>&1 || groupadd docker
  usermod -aG docker deploy
  local home ssh_dir
  home="$(getent passwd deploy | cut -d: -f6)"
  ssh_dir="$home/.ssh"
  install -d -m 0700 -o deploy -g deploy "$ssh_dir"
  if [ "$(cat "$ssh_dir/authorized_keys" 2>/dev/null || true)" != "$DEPLOY_SSH_PUBLIC_KEY" ]; then
    printf '%s\n' "$DEPLOY_SSH_PUBLIC_KEY" >"$ssh_dir/authorized_keys"
  fi
  chown deploy:deploy "$ssh_dir/authorized_keys"
  chmod 0600 "$ssh_dir/authorized_keys"
}

# --- Paso 8: sshd ------------------------------------------------------------------------------------------------
# El `01-` va antes que el `50-cloud-init.conf` de la imagen: en sshd gana el primer valor leído.
step_sshd() {
  local want prev=''
  want="$(printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\nAllowUsers %s deploy' "$ADMIN_USER")"
  [ -f "$LV_SSHD_DROPIN" ] && prev="$(cat "$LV_SSHD_DROPIN")"
  if [ "$prev" = "$want" ]; then log "$LV_SSHD_DROPIN ya está como se espera"; return 0; fi
  install -d -m 0755 "$(dirname "$LV_SSHD_DROPIN")" /run/sshd
  printf '%s\n' "$want" >"$LV_SSHD_DROPIN"
  chmod 0644 "$LV_SSHD_DROPIN"
  if ! sshd -t; then
    if [ -n "$prev" ]; then printf '%s\n' "$prev" >"$LV_SSHD_DROPIN"; else rm -f "$LV_SSHD_DROPIN"; fi
    die "sshd -t rechaza la configuración: no reinicio ssh"
  fi
  systemctl restart ssh
}

# --- Paso 9: directorio de despliegue ----------------------------------------------------------------------------
step_deploy_dir() {
  install -d -m 0755 -o deploy -g deploy "$LV_DEPLOY_DIR"
}

# --- Paso 10: regla 12.7 (metadatos) -----------------------------------------------------------------------------
# Dos unidades con el mismo ExecStart idempotente (N5): la primera corre cada vez que arranca Docker y queda `active`;
# la segunda, que no arranca Docker, la repite el temporizador cada 5 minutos. Nunca `netfilter-persistent save`.
GUARD_EXEC="/bin/sh -c 'iptables -C DOCKER-USER -d 169.254.169.254/32 -j DROP 2>/dev/null || iptables -I DOCKER-USER 1 -d 169.254.169.254/32 -j DROP'"
write_guard_units() { # directorio destino
  local d="$1"
  install -d -m 0755 "$d"
  cat >"$d/linkvault-metadata-guard.service" <<EOF
[Unit]
Description=LinkVault: los contenedores no llegan a la direccion de metadatos (35b 12.7)
After=docker.service netfilter-persistent.service
Requires=docker.service
PartOf=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$GUARD_EXEC

[Install]
WantedBy=docker.service
EOF
  cat >"$d/linkvault-metadata-guard-recheck.service" <<EOF
[Unit]
Description=LinkVault: repite la regla de metadatos si algo vacio DOCKER-USER (35b 12.7)
After=docker.service
Requisite=docker.service

[Service]
Type=oneshot
ExecStart=$GUARD_EXEC
EOF
  cat >"$d/linkvault-metadata-guard.timer" <<'EOF'
[Unit]
Description=LinkVault: repasa la regla de metadatos cada 5 minutos

[Timer]
OnBootSec=5min
OnUnitActiveSec=5min
Unit=linkvault-metadata-guard-recheck.service

[Install]
WantedBy=timers.target
EOF
}
step_metadata_guard() {
  write_guard_units "$LV_UNIT_DIR"
  systemctl daemon-reload
  systemctl enable --now linkvault-metadata-guard.service
  systemctl enable --now linkvault-metadata-guard.timer
}

# --- Marca de fin ------------------------------------------------------------------------------------------------
write_ok_marker() {
  printf 'LINKVAULT-HOST-SETUP-OK sha256=%s\n' "$SELF_SHA" >"$LV_CONSOLE" 2>/dev/null || true
  printf 'LINKVAULT-HOST-SETUP-OK sha256=%s\n' "$SELF_SHA"
}

main() {
  STEP=0
  [ "$(id -u)" = 0 ] || die "hay que ejecutarlo como root (sudo bash)"
  self_install
  read_env
  STEP=1; log "UTC"; step_timezone
  STEP=2; log "actualización"; step_update
  STEP=3; log "cortafuegos"; step_firewall
  STEP=4; log "Docker"; step_docker
  STEP=5; log "fail2ban"; step_fail2ban
  STEP=6; log "unattended-upgrades"; step_unattended
  STEP=7; log "usuario deploy"; step_deploy_user
  STEP=8; log "sshd"; step_sshd
  STEP=9; log "directorio de despliegue"; step_deploy_dir
  STEP=10; log "regla de metadatos"; step_metadata_guard
  STEP=11; write_ok_marker
}

# Solo se ejecuta si lo lanzan como programa (cloud-init o `sudo bash host-setup.sh`), no si lo cargan con `source`.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
