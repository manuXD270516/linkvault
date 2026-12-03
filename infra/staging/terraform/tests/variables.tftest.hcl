# Validaciones de las variables (tarea 1.2). Todos los ficheros de test llevan `mock_provider "oci"`: `terraform test`
# no depende de la cuenta ni de la red. Las `expect_failures` se declaran sobre la variable que debe rechazar.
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


run "accepts_valid_variables" {
  command = plan
}

run "rejects_boot_volume_over_100" {
  command = plan
  variables {
    boot_volume_size_in_gbs = 101
  }
  expect_failures = [var.boot_volume_size_in_gbs]
}

run "rejects_boot_volume_under_50" {
  command = plan
  variables {
    boot_volume_size_in_gbs = 49
  }
  expect_failures = [var.boot_volume_size_in_gbs]
}

run "rejects_availability_domain_4" {
  command = plan
  variables {
    availability_domain_number = 4
  }
  expect_failures = [var.availability_domain_number]
}

run "rejects_private_key_as_deploy_key" {
  command = plan
  variables {
    deploy_ssh_public_key = "-----BEGIN OPENSSH PRIVATE KEY-----"
  }
  expect_failures = [var.deploy_ssh_public_key]
}

run "rejects_deploy_key_with_comment" {
  command = plan
  variables {
    deploy_ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl deploy@mock"
  }
  expect_failures = [var.deploy_ssh_public_key]
}

run "rejects_non_ed25519_admin_key" {
  command = plan
  variables {
    admin_ssh_public_key = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC mock"
  }
  expect_failures = [var.admin_ssh_public_key]
}

run "requires_alert_email_when_payg" {
  command = plan
  variables {
    governance_enabled  = true
    payg_budget_enabled = true
  }
  expect_failures = [var.budget_alert_email]
}

run "accepts_alert_email_when_payg" {
  command = plan
  variables {
    governance_enabled  = true
    payg_budget_enabled = true
    budget_alert_email  = "alertas@example.invalid"
  }
}
