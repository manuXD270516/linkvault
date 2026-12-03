# Compartimento, VCN y red del host (design D1). Todo Always Free o sin coste. Solo se abren 22, 80 y 443 por TCP y
# ICMP tipo 3; la lista de seguridad por defecto de la VCN queda SIN reglas y la subred usa solo la de staging.

resource "oci_identity_compartment" "staging" {
  compartment_id = var.tenancy_ocid
  name           = "linkvault-staging"
  description    = "LinkVault staging (Terraform, ADR-073)"
}

resource "oci_core_vcn" "staging" {
  compartment_id = oci_identity_compartment.staging.id
  display_name   = "linkvault-vcn"
  cidr_blocks    = ["10.0.0.0/16"]
  dns_label      = "linkvaultvcn"
}

resource "oci_core_internet_gateway" "staging" {
  compartment_id = oci_identity_compartment.staging.id
  vcn_id         = oci_core_vcn.staging.id
  display_name   = "linkvault-igw"
  enabled        = true
}

resource "oci_core_route_table" "staging" {
  compartment_id = oci_identity_compartment.staging.id
  vcn_id         = oci_core_vcn.staging.id
  display_name   = "linkvault-rt"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.staging.id
  }
}

resource "oci_core_security_list" "staging" {
  compartment_id = oci_identity_compartment.staging.id
  vcn_id         = oci_core_vcn.staging.id
  display_name   = "linkvault-staging"

  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
    stateless   = false
  }

  ingress_security_rules {
    protocol  = "6" # TCP
    source    = "0.0.0.0/0"
    stateless = false
    tcp_options {
      min = 22
      max = 22
    }
  }

  ingress_security_rules {
    protocol  = "6"
    source    = "0.0.0.0/0"
    stateless = false
    tcp_options {
      min = 80
      max = 80
    }
  }

  ingress_security_rules {
    protocol  = "6"
    source    = "0.0.0.0/0"
    stateless = false
    tcp_options {
      min = 443
      max = 443
    }
  }

  ingress_security_rules {
    protocol  = "1" # ICMP
    source    = "0.0.0.0/0"
    stateless = false
    icmp_options {
      type = 3
    }
  }
}

# La lista por defecto de la VCN, adoptada y sin ninguna regla (ni de entrada ni de salida).
resource "oci_core_default_security_list" "staging" {
  manage_default_resource_id = oci_core_vcn.staging.default_security_list_id
  display_name               = "linkvault-default-sin-reglas"
}

resource "oci_core_subnet" "staging" {
  compartment_id    = oci_identity_compartment.staging.id
  vcn_id            = oci_core_vcn.staging.id
  display_name      = "linkvault-subred-publica"
  cidr_block        = "10.0.0.0/24"
  dns_label         = "publica"
  route_table_id    = oci_core_route_table.staging.id
  security_list_ids = [oci_core_security_list.staging.id]
}
