variable "tenancy_ocid" {
  description = "OCID del tenancy (raíz). No se versiona: va en terraform.tfvars."
  type        = string

  validation {
    condition     = startswith(var.tenancy_ocid, "ocid1.tenancy.")
    error_message = "tenancy_ocid tiene que ser un OCID de tenancy (ocid1.tenancy.…)."
  }
}

variable "region" {
  description = "Región de origen (home region) del tenancy. Una distinta falla en el plan (precondición de la instancia)."
  type        = string
}

variable "config_file_profile" {
  description = "Perfil de ~/.oci/config con la clave de API de la sesión (o el token de sesión)."
  type        = string
  default     = "DEFAULT"
}

variable "oci_auth" {
  description = "Método de autenticación del proveedor: ApiKey (clave de API de la sesión) o SecurityToken (oci session authenticate; exige la CLI oci)."
  type        = string
  default     = "ApiKey"

  validation {
    condition     = contains(["ApiKey", "SecurityToken"], var.oci_auth)
    error_message = "oci_auth admite ApiKey o SecurityToken."
  }
}

variable "availability_domain_number" {
  description = "Dominio de disponibilidad (1-3). Cambiarlo es la forma de probar otro ante «Out of host capacity»."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2, 3], var.availability_domain_number)
    error_message = "availability_domain_number tiene que ser 1, 2 o 3."
  }
}

variable "fault_domain" {
  description = "Dominio de fallo opcional (FAULT-DOMAIN-1..3) dentro del dominio de disponibilidad; null = que lo elija Oracle."
  type        = string
  default     = null

  validation {
    condition     = var.fault_domain == null || contains(["FAULT-DOMAIN-1", "FAULT-DOMAIN-2", "FAULT-DOMAIN-3"], coalesce(var.fault_domain, "-"))
    error_message = "fault_domain tiene que ser null o FAULT-DOMAIN-1, FAULT-DOMAIN-2 o FAULT-DOMAIN-3."
  }
}

variable "image_ocid" {
  description = "OCID de la imagen Ubuntu 24.04 aarch64. Se fija a propósito (D3): cada imagen nueva propondría reemplazar el disco."
  type        = string

  validation {
    condition     = startswith(var.image_ocid, "ocid1.image.")
    error_message = "image_ocid tiene que ser un OCID de imagen (ocid1.image.…)."
  }
}

variable "boot_volume_size_in_gbs" {
  description = "Tamaño del volumen de arranque en GB (50-100; el Always Free son 200 GB en total)."
  type        = number
  default     = 50

  validation {
    condition     = var.boot_volume_size_in_gbs >= 50 && var.boot_volume_size_in_gbs <= 100
    error_message = "boot_volume_size_in_gbs tiene que estar entre 50 y 100."
  }
}

variable "admin_ssh_public_key" {
  description = "Clave pública ed25519 del usuario administrador (ubuntu). Una sola línea; puede llevar comentario."
  type        = string

  validation {
    condition = (
      startswith(var.admin_ssh_public_key, "ssh-ed25519 ")
      && !strcontains(var.admin_ssh_public_key, "PRIVATE KEY")
      && length(split("\n", trimspace(var.admin_ssh_public_key))) == 1
    )
    error_message = "admin_ssh_public_key tiene que ser una clave PÚBLICA ed25519 de una línea (ssh-ed25519 …)."
  }
}

variable "deploy_ssh_public_key" {
  description = "Clave pública ed25519 del usuario de despliegue (deploy), SIN comentario: ssh-ed25519 <base64>."
  type        = string

  validation {
    condition = (
      can(regex("^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$", var.deploy_ssh_public_key))
      && !strcontains(var.deploy_ssh_public_key, "PRIVATE KEY")
    )
    error_message = "deploy_ssh_public_key tiene que ser exactamente 'ssh-ed25519 <base64>', sin comentario y sin clave privada."
  }
}

variable "governance_enabled" {
  description = "Cuotas de compute y de almacenamiento. Se enciende al tomar la decisión de pago por uso de 35b 5.10 (sea sí o no)."
  type        = bool
  default     = false
}

variable "payg_budget_enabled" {
  description = "Presupuesto de 1 con alertas real y de pronóstico. Solo si la decisión de 35b 5.10 es pasar a pago por uso (con governance_enabled)."
  type        = bool
  default     = false
}

variable "budget_alert_email" {
  description = "Correo de las alertas del presupuesto; obligatorio solo con payg_budget_enabled. No se versiona."
  type        = string
  default     = null

  validation {
    condition     = !var.payg_budget_enabled || (var.budget_alert_email != null && can(regex("^[^@[:space:]]+@[^@[:space:]]+$", coalesce(var.budget_alert_email, "-"))))
    error_message = "budget_alert_email es obligatorio (un correo) cuando payg_budget_enabled = true."
  }
}
