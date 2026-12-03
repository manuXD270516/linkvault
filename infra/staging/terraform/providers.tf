# Un solo bloque de proveedor, sin `alias` (design D2, ADR-073).
#
# `disable_auto_retries = true`: ni el proveedor reintenta por su cuenta. Un `apply` es un intento (D7). No se declara
# `retries_config_file`, que tendría prioridad sobre esta opción (supuesto S1). `plan-check.mjs` exige este valor en la
# configuración de cada plan.
provider "oci" {
  config_file_profile  = var.config_file_profile
  region               = var.region
  auth                 = var.oci_auth
  disable_auto_retries = true
}
