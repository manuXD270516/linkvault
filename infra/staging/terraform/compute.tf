# La instancia A1 y su IP reservada (design D1, D3, D8). La forma es un LITERAL, no una variable: cambiarla exige un
# commit que `plan-check.mjs` y el guardia del repositorio rechazan (regla de corte de costo 2: exactamente 2 OCPU / 12 GB).

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

data "oci_identity_tenancy" "this" {
  tenancy_id = var.tenancy_ocid
}

data "oci_identity_regions" "all" {}

# Solo informativa (outputs.tf): la imagen real es var.image_ocid; usar «la última» propondría reemplazar el disco.
data "oci_core_images" "latest_ubuntu" {
  compartment_id           = var.tenancy_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = "VM.Standard.A1.Flex"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

locals {
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[var.availability_domain_number - 1].name
  home_region_name    = one([for r in data.oci_identity_regions.all.regions : r.name if r.key == data.oci_identity_tenancy.this.home_region_key])

  # Entrega del primer arranque (D4): el script va en base64 con `filebase64`, SIN pasar por la plantilla; la plantilla
  # solo recibe valores públicos.
  cloud_init = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    script_b64            = filebase64("${path.module}/host-setup.sh")
    deploy_ssh_public_key = var.deploy_ssh_public_key
    admin_user            = "ubuntu"
  })
}

resource "oci_core_instance" "staging" {
  compartment_id      = oci_identity_compartment.staging.id
  availability_domain = local.availability_domain
  fault_domain        = var.fault_domain
  display_name        = "linkvault-staging"

  shape = "VM.Standard.A1.Flex"
  shape_config {
    ocpus         = 2
    memory_in_gbs = 12
  }

  # Un volumen de arranque huérfano ocuparía cupo gratuito sin que nadie lo vea (debate R3).
  preserve_boot_volume = false

  source_details {
    source_type                     = "image"
    source_id                       = var.image_ocid
    boot_volume_size_in_gbs         = var.boot_volume_size_in_gbs
    boot_volume_vpus_per_gb         = 10 # uno mayor se factura con pago por uso
    is_preserve_boot_volume_enabled = false
  }

  # Sin IP pública en la VNIC: la reservada se asocia a su IP privada (oci_core_public_ip.staging).
  create_vnic_details {
    subnet_id        = oci_core_subnet.staging.id
    assign_public_ip = false
    display_name     = "linkvault-staging-vnic"
  }

  metadata = {
    ssh_authorized_keys = var.admin_ssh_public_key
    user_data           = base64encode(local.cloud_init)
  }

  # Sin efecto mientras la cuota no exista (count = 0 en governance.tf).
  depends_on = [oci_limits_quota.staging]

  lifecycle {
    prevent_destroy = true

    # En 9.15.0 cambiar user_data o ssh_authorized_keys fuerza el REEMPLAZO de la instancia (supuesto S5, comprobado).
    # Un cambio de configuración nunca reemplaza el host: se edita host-setup.sh y se reejecuta por scp + sudo bash (D8).
    ignore_changes = [metadata["user_data"], metadata["ssh_authorized_keys"]]

    precondition {
      condition     = var.region == local.home_region_name
      error_message = "region tiene que ser la región de origen del tenancy: los recursos Always Free solo existen allí."
    }
  }
}

data "oci_core_vnic_attachments" "staging" {
  compartment_id = oci_identity_compartment.staging.id
  instance_id    = oci_core_instance.staging.id
}

data "oci_core_private_ips" "staging" {
  vnic_id = data.oci_core_vnic_attachments.staging.vnic_attachments[0].vnic_id
}

# IP pública RESERVADA, asociada a la IP privada de la VNIC: sin efímera previa que quitar (runbook §8).
resource "oci_core_public_ip" "staging" {
  compartment_id = oci_identity_compartment.staging.id
  display_name   = "linkvault-staging-ip"
  lifetime       = "RESERVED"
  private_ip_id  = data.oci_core_private_ips.staging.private_ips[0].id

  lifecycle {
    prevent_destroy = true
  }
}
