# Instancia, IP y primer arranque (tareas 1.4 y 1.6, design D1, D3, D4). `lifecycle` (prevent_destroy, ignore_changes) no
# se ve desde `terraform test`: lo vigilan `plan-check.mjs` (un delete o replace) y el guardia del repositorio (tarea 4.x).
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


run "instance_shape_is_a1_with_2_ocpu_and_12_gb" {
  command = plan

  assert {
    condition     = oci_core_instance.staging.shape == "VM.Standard.A1.Flex"
    error_message = "La forma tiene que ser VM.Standard.A1.Flex."
  }

  assert {
    condition     = oci_core_instance.staging.shape_config[0].ocpus == 2 && oci_core_instance.staging.shape_config[0].memory_in_gbs == 12
    error_message = "La instancia tiene que ser de 2 OCPU y 12 GB (regla de corte 2)."
  }

  assert {
    condition     = tostring(oci_core_instance.staging.source_details[0].boot_volume_vpus_per_gb) == "10"
    error_message = "El rendimiento del volumen tiene que ser 10 VPU/GB (uno mayor se factura)."
  }
}

run "boot_volume_is_never_preserved" {
  command = plan

  assert {
    condition     = oci_core_instance.staging.preserve_boot_volume == false
    error_message = "preserve_boot_volume tiene que ser false."
  }

  assert {
    condition     = oci_core_instance.staging.source_details[0].is_preserve_boot_volume_enabled == false
    error_message = "is_preserve_boot_volume_enabled tiene que ser false."
  }
}

run "public_ip_is_reserved_without_ephemeral" {
  command = plan

  assert {
    condition     = oci_core_public_ip.staging.lifetime == "RESERVED"
    error_message = "La IP pública tiene que ser RESERVED."
  }

  assert {
    condition     = tostring(oci_core_instance.staging.create_vnic_details[0].assign_public_ip) == "false"
    error_message = "La VNIC no puede crearse con IP pública efímera."
  }
}

run "image_comes_from_variable_not_from_data_source" {
  command = plan

  assert {
    condition     = oci_core_instance.staging.source_details[0].source_id == var.image_ocid
    error_message = "La imagen sale de var.image_ocid, no de una fuente de datos (D3)."
  }
}

run "rejects_region_other_than_home" {
  command = plan
  variables {
    region = "mock-region-2"
  }
  expect_failures = [oci_core_instance.staging]
}

run "user_data_carries_script_in_base64_and_no_private_key" {
  command = plan

  assert {
    condition     = strcontains(base64decode(oci_core_instance.staging.metadata["user_data"]), filebase64("host-setup.sh"))
    error_message = "El user_data tiene que llevar el script en base64 (filebase64), sin pasar por la plantilla."
  }

  assert {
    condition     = strcontains(base64decode(oci_core_instance.staging.metadata["user_data"]), "encoding: b64")
    error_message = "write_files tiene que declarar encoding: b64."
  }

  assert {
    condition     = !strcontains(base64decode(oci_core_instance.staging.metadata["user_data"]), "PRIVATE KEY")
    error_message = "El user_data no puede llevar ninguna clave privada."
  }

  assert {
    condition     = strcontains(base64decode(oci_core_instance.staging.metadata["user_data"]), "DEPLOY_SSH_PUBLIC_KEY=${var.deploy_ssh_public_key}")
    error_message = "El user_data tiene que llevar la clave pública de deploy en host-setup.env."
  }
}

run "metadata_fits_in_32000_bytes" {
  command = plan

  # S9: el límite de Oracle es de 32 000 bytes para todo `metadata` (+ extendedMetadata) ya codificado.
  assert {
    condition     = length(oci_core_instance.staging.metadata["user_data"]) + length(oci_core_instance.staging.metadata["ssh_authorized_keys"]) + length("user_data") + length("ssh_authorized_keys") < 32000
    error_message = "El metadata codificado supera los 32 000 bytes de Oracle."
  }
}
