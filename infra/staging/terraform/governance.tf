# Cuotas y presupuesto (design D1, Q2): se encienden con la decisión de pago por uso de 35b 5.10, no en el primer
# `apply`. Las tres cuotas son por dominio de disponibilidad (supuesto S6): sin `where request.ad` se aplicarían a CADA
# dominio, así que las sentencias fijan el dominio elegido y ponen cero en el resto.

locals {
  quota_ad = local.availability_domain
}

resource "oci_limits_quota" "staging" {
  count = var.governance_enabled ? 1 : 0

  compartment_id = var.tenancy_ocid # las cuotas viven en el compartimento raíz
  name           = "linkvault-staging-a1"
  description    = "A1 con 2 OCPU, 12 GB y 200 GB de almacenamiento en el dominio elegido, cero en los demás (ADR-073)"

  statements = [
    "Set compute-core quota standard-a1-core-count to 2 in tenancy where request.ad = '${local.quota_ad}'",
    "Zero compute-core quota standard-a1-core-count in tenancy where request.ad != '${local.quota_ad}'",
    "Set compute-memory quota standard-a1-memory-count to 12 in tenancy where request.ad = '${local.quota_ad}'",
    "Zero compute-memory quota standard-a1-memory-count in tenancy where request.ad != '${local.quota_ad}'",
    "Set block-storage quota total-storage-gb to 200 in tenancy where request.ad = '${local.quota_ad}'",
    "Zero block-storage quota total-storage-gb in tenancy where request.ad != '${local.quota_ad}'",
  ]
}

resource "oci_budget_budget" "staging" {
  count = var.governance_enabled && var.payg_budget_enabled ? 1 : 0

  compartment_id = var.tenancy_ocid # los presupuestos viven en el compartimento raíz
  display_name   = "linkvault-staging-1"
  description    = "Presupuesto de 1 al mes sobre el compartimento de staging (ADR-073)"
  amount         = 1
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [oci_identity_compartment.staging.id]
}

resource "oci_budget_alert_rule" "actual" {
  count = var.governance_enabled && var.payg_budget_enabled ? 1 : 0

  budget_id      = oci_budget_budget.staging[0].id
  display_name   = "linkvault-gasto-real-100"
  type           = "ACTUAL"
  threshold      = 100
  threshold_type = "PERCENTAGE"
  recipients     = var.budget_alert_email
  message        = "El gasto real de linkvault-staging llegó al 100 % del presupuesto de 1."
}

resource "oci_budget_alert_rule" "forecast" {
  count = var.governance_enabled && var.payg_budget_enabled ? 1 : 0

  budget_id      = oci_budget_budget.staging[0].id
  display_name   = "linkvault-pronostico-100"
  type           = "FORECAST"
  threshold      = 100
  threshold_type = "PERCENTAGE"
  recipients     = var.budget_alert_email
  message        = "El pronóstico de gasto de linkvault-staging llegará al 100 % del presupuesto de 1."
}
