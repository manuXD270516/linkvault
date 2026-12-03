#!/usr/bin/env bash
# ===================================================================================================================
# host-key.sh: obtiene la clave pública ed25519 del host de staging del HISTORIAL DE CONSOLA de la instancia
# (change `staging-host-iac`, design D5; 35b D3 y tarea 5.6). Solo lectura, sin red hacia el host y sin reintentos:
# nunca `ssh-keyscan` ni aceptar la primera conexión. El canal es la consola de Oracle sobre TLS con MFA, no el puerto
# 22 que se quiere autenticar.
#
# Uso:
#   host-key.sh --from-file <historial>   (por defecto) historial copiado de la consola web:
#                                         Instancia → More actions → Console history → Capture → copiar a un fichero
#                                         FUERA del repositorio.
#   host-key.sh --instance <ocid>         opcional, con la CLI `oci`: captura el historial, lo lee y borra la captura.
#
# Exige `LINKVAULT-HOST-SETUP-OK` (la marca de fin de host-setup.sh). Falla (código 1) si: no hay marca de fin; la
# última marca del historial es `LINKVAULT-HOST-SETUP-FAILED step=<n>` (una ejecución posterior fallida pesa más que una
# marca de éxito anterior); hay un error de cloud-init después de la última marca de fin; no hay bloque
# `-----BEGIN SSH HOST KEY KEYS-----`; o no hay exactamente UNA línea `ssh-ed25519` en esos bloques. Código 2: uso.
#
# Salida (código 0): dos líneas, la clave sin comentario y su huella.
#   ssh-ed25519 AAAA…
#   SHA256:…
# La clave es el valor de STAGING_SSH_HOST_KEY (35b 6.1) y la huella va a infra/README.md.
# ===================================================================================================================
set -uo pipefail

die() { printf 'host-key.sh: %s\n' "$*" >&2; exit "${CODE:-1}"; }
usage() { CODE=2 die "uso: host-key.sh --from-file <historial> | --instance <ocid>"; }

FROM_FILE='' INSTANCE=''
while [ $# -gt 0 ]; do
  case "$1" in
    --from-file) FROM_FILE="${2:-}"; shift 2 || usage ;;
    --instance) INSTANCE="${2:-}"; shift 2 || usage ;;
    -h | --help) usage ;;
    *) CODE=2 die "opción desconocida: $1" ;;
  esac
done
[ -n "$FROM_FILE" ] || [ -n "$INSTANCE" ] || usage
[ -z "$FROM_FILE" ] || [ -z "$INSTANCE" ] || CODE=2 die "--from-file e --instance son excluyentes"

TMP="$(mktemp -d)"
CAPTURE_ID=''
cleanup() {
  if [ -n "$CAPTURE_ID" ]; then oci compute console-history delete --instance-console-history-id "$CAPTURE_ID" --force >/dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

if [ -n "$INSTANCE" ]; then
  [[ "$INSTANCE" =~ ^ocid1\.instance\.[A-Za-z0-9._-]+$ ]] || CODE=2 die "--instance espera un OCID de instancia (ocid1.instance.…)"
  command -v oci >/dev/null 2>&1 || CODE=2 die "--instance necesita la CLI oci; sin ella usá --from-file con el historial copiado de la consola web"
  # Una sola captura; `--wait-for-state` es de la propia CLI, aquí no hay bucle ni reintento.
  CAPTURE_ID="$(oci compute console-history capture --instance-id "$INSTANCE" --wait-for-state SUCCEEDED --query 'data.id' --raw-output)" \
    || die "la captura del historial falló (no lo repito)"
  oci compute console-history get-content --instance-console-history-id "$CAPTURE_ID" --file "$TMP/history" --length 1048576 >/dev/null \
    || die "no pude leer el historial capturado (no lo repito)"
  FROM_FILE="$TMP/history"
fi
[ -r "$FROM_FILE" ] || CODE=2 die "no puedo leer el historial: $FROM_FILE"

tr -d '\r' <"$FROM_FILE" >"$TMP/h"
awk '
  /LINKVAULT-HOST-SETUP-OK/ { last = "OK"; cerr = 0 }
  /LINKVAULT-HOST-SETUP-FAILED/ { last = "FAILED"; step = ""; if (match($0, /step=[0-9]+/)) step = substr($0, RSTART, RLENGTH) }
  /Failed run of stage|Failed to run module|Running module [^ ]+ .*failed|cloud-init.*(ERROR|Traceback)/ { if (last == "OK") cerr = 1 }
  /-----BEGIN SSH HOST KEY KEYS-----/ { inb = 1; nb++; next }
  /-----END SSH HOST KEY KEYS-----/ { inb = 0; next }
  inb && match($0, /ssh-ed25519 [A-Za-z0-9+\/]+=*/) { nk++; if (nk == 1) key = substr($0, RSTART, RLENGTH) }
  END { print "LAST=" last; print "STEP=" step; print "CERR=" cerr + 0; print "BLOCKS=" nb + 0; print "NKEYS=" nk + 0; print "KEY=" key }
' "$TMP/h" >"$TMP/r"
get() { sed -n "s/^$1=//p" "$TMP/r"; }

last="$(get LAST)"
if [ "$last" = FAILED ]; then
  die "el historial termina con LINKVAULT-HOST-SETUP-FAILED $(get STEP): host-setup.sh falló en ese paso. Mirá el historial y /var/log/cloud-init-output.log; no lo repito"
fi
[ "$last" = OK ] || die "el historial no tiene LINKVAULT-HOST-SETUP-OK: el primer arranque no terminó o falló. Mirá el historial de consola; no lo repito"
[ "$(get CERR)" = 0 ] || die "hay un error de cloud-init después de LINKVAULT-HOST-SETUP-OK; mirá el historial; no lo repito"
[ "$(get BLOCKS)" -gt 0 ] || die "no encuentro el bloque -----BEGIN SSH HOST KEY KEYS----- en el historial (¿captura demasiado corta?)"
[ "$(get NKEYS)" = 1 ] || die "hay $(get NKEYS) líneas ssh-ed25519 en los bloques de claves y se espera exactamente 1: no elijo una por vos"

key="$(get KEY)"
fp="$(printf '%s\n' "$key" | ssh-keygen -lf - 2>/dev/null | cut -d' ' -f2)"
[[ "$fp" == SHA256:* ]] || die "ssh-keygen no pudo calcular la huella de la clave extraída"
printf '%s\n%s\n' "$key" "$fp"
