# Red del host (tarea 1.3, design D1): solo 22, 80 y 443 por TCP e ICMP tipo 3; la lista por defecto, sin reglas.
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


run "security_list_opens_only_22_80_443" {
  command = plan

  assert {
    condition = toset([
      for r in oci_core_security_list.staging.ingress_security_rules : r.tcp_options[0].min if r.protocol == "6"
    ]) == toset([22, 80, 443])
    error_message = "La lista de seguridad tiene que abrir por TCP solo 22, 80 y 443."
  }

  assert {
    condition = alltrue([
      for r in oci_core_security_list.staging.ingress_security_rules :
      r.tcp_options[0].min == r.tcp_options[0].max if r.protocol == "6"
    ])
    error_message = "Cada regla TCP tiene que ser de un solo puerto (min = max)."
  }

  assert {
    condition = alltrue([
      for r in oci_core_security_list.staging.ingress_security_rules : contains(["6", "1"], r.protocol)
    ])
    error_message = "Solo TCP (6) e ICMP (1) en la entrada."
  }

  assert {
    condition = [
      for r in oci_core_security_list.staging.ingress_security_rules : r.icmp_options[0].type if r.protocol == "1"
    ] == [3]
    error_message = "El único ICMP admitido es el tipo 3."
  }

  assert {
    condition     = alltrue([for r in oci_core_security_list.staging.ingress_security_rules : r.source == "0.0.0.0/0"])
    error_message = "El origen de las reglas de entrada es 0.0.0.0/0."
  }
}

run "default_security_list_has_no_rules" {
  command = plan

  assert {
    condition     = length(oci_core_default_security_list.staging.ingress_security_rules) == 0
    error_message = "La lista de seguridad por defecto no puede tener reglas de entrada."
  }

  assert {
    condition     = length(oci_core_default_security_list.staging.egress_security_rules) == 0
    error_message = "La lista de seguridad por defecto no puede tener reglas de salida."
  }
}

run "subnet_uses_only_the_staging_security_list" {
  command = plan

  assert {
    condition     = length(oci_core_subnet.staging.security_list_ids) == 1
    error_message = "La subred tiene que usar una sola lista de seguridad."
  }
}
