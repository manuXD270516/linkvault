# Salidas (design D1). NO se copian a notas ni a PR: el repositorio es público. Se vuelcan a un fichero fuera del
# repositorio y se leen con `node` (README).
output "public_ip" {
  description = "IP pública reservada del host."
  value       = oci_core_public_ip.staging.ip_address
}

output "instance_id" {
  description = "OCID de la instancia."
  value       = oci_core_instance.staging.id
}

output "latest_ubuntu_image_id" {
  description = "Informativa: la última imagen Ubuntu 24.04 aarch64 compatible. No se usa para crear nada (D3)."
  value       = try(data.oci_core_images.latest_ubuntu.images[0].id, null)
}
