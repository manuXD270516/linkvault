# Versiones exactas (design D2). El fichero de bloqueo `.terraform.lock.hcl` se versiona, con hashes de
# windows_amd64, linux_amd64 y linux_arm64. `tf.sh` lee `.terraform-version` y se niega con otra versión.
terraform {
  required_version = "= 1.17.3"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "9.15.0"
    }
  }

  # Backend local SIN `path`: la ruta del estado entra por `init -backend-config="path=…"` (tf.sh, LV_TF_STATE) y
  # tiene que estar fuera de todo repositorio (design D6).
  backend "local" {}
}
