# Cuotas y presupuesto (tarea 1.5, design D1, Q2, supuesto S6): solo con sus interruptores.
mock_provider "oci" {
  mock_data "oci_identity_availability_domains" {
    defaults = {
      availability_domains = [
        { compartment_id = "ocid1.tenancy.oc1..mock", id = "ocid1.availabilitydomain.oc1..mock1", name = "mock:AD-1" },
        { compartment_id = "ocid1.tenancy.oc1..mock", id = "ocid1.availabilitydomain.oc1..mock2", name = "mock:AD-2" },
        { compartment_id = "ocid1.tenancy.oc1..mock", id = "ocid1.availabilitydomain.oc1..mock3", name = "mock:AD-3" },
      ]
    }
  }
  mock_data "oci_identity_tenancy" {
    defaults = {
      home_region_key = "MOCK"
    }
  }
  mock_data "oci_identity_regions" {
    defaults = {
      regions = [
        { key = "MOCK", name = "mock-region-1" },
        { key = "OTRA", name = "mock-region-2" },
      ]
    }
  }
}

variables {
  tenancy_ocid          = "ocid1.tenancy.oc1..mock"
  region                = "mock-region-1"
  image_ocid            = "ocid1.image.oc1..mock"
  admin_ssh_public_key  = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl admin@mock"
  deploy_ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
}


run "no_governance_by_default" {
  command = plan

  assert {
    condition     = length(oci_limits_quota.staging) == 0 && length(oci_budget_budget.staging) == 0
    error_message = "Sin interruptores no puede haber cuotas ni presupuesto."
  }

  assert {
    condition     = length(oci_budget_alert_rule.actual) == 0 && length(oci_budget_alert_rule.forecast) == 0
    error_message = "Sin interruptores no puede haber reglas de alerta."
  }
}

run "quota_without_budget_when_governance_only" {
  command = plan
  variables {
    governance_enabled = true
  }

  assert {
    condition     = length(oci_limits_quota.staging) == 1
    error_message = "governance_enabled crea la cuota."
  }

  assert {
    condition     = length(oci_budget_budget.staging) == 0 && length(oci_budget_alert_rule.actual) == 0 && length(oci_budget_alert_rule.forecast) == 0
    error_message = "Sin payg_budget_enabled no hay presupuesto ni alertas."
  }
}

run "budget_with_actual_and_forecast_alerts_when_payg" {
  command = plan
  variables {
    governance_enabled  = true
    payg_budget_enabled = true
    budget_alert_email  = "alertas@example.invalid"
  }

  assert {
    condition     = length(oci_budget_budget.staging) == 1 && oci_budget_budget.staging[0].amount == 1
    error_message = "El presupuesto es de 1."
  }

  assert {
    condition     = oci_budget_alert_rule.actual[0].type == "ACTUAL" && oci_budget_alert_rule.forecast[0].type == "FORECAST"
    error_message = "Tiene que haber una alerta ACTUAL y otra FORECAST."
  }

  assert {
    condition     = oci_budget_alert_rule.actual[0].threshold == 100 && oci_budget_alert_rule.forecast[0].threshold == 100
    error_message = "Las dos alertas son al 100 %."
  }
}

run "quota_limits_a1_to_2_ocpu_and_12_gb" {
  command = plan
  variables {
    governance_enabled = true
  }

  # Las tres cuotas son por dominio de disponibilidad (S6): se fijan en el dominio elegido y van a cero en el resto.
  assert {
    condition = alltrue([
      for s in [
        "Set compute-core quota standard-a1-core-count to 2 in tenancy where request.ad = 'mock:AD-1'",
        "Zero compute-core quota standard-a1-core-count in tenancy where request.ad != 'mock:AD-1'",
        "Set compute-memory quota standard-a1-memory-count to 12 in tenancy where request.ad = 'mock:AD-1'",
        "Zero compute-memory quota standard-a1-memory-count in tenancy where request.ad != 'mock:AD-1'",
        "Set block-storage quota total-storage-gb to 200 in tenancy where request.ad = 'mock:AD-1'",
        "Zero block-storage quota total-storage-gb in tenancy where request.ad != 'mock:AD-1'",
      ] : contains(oci_limits_quota.staging[0].statements, s)
    ])
    error_message = "Las sentencias de cuota tienen que fijar 2 OCPU, 12 GB y 200 GB en el dominio elegido y cero en el resto."
  }

  assert {
    condition     = length(oci_limits_quota.staging[0].statements) == 6
    error_message = "Solo las seis sentencias esperadas."
  }
}
