# ==============================================================================
# OCI SIDE
# ==============================================================================
#
# A VCN with one private subnet and no internet, NAT or service gateway: the
# only way in or out is the DRG (the VPN), plus the Bastion service, which
# reaches the VM from inside the subnet.
# ==============================================================================

resource "oci_core_vcn" "lab" {
  compartment_id = var.compartment_ocid
  cidr_blocks    = [var.oci_cidr]
  display_name   = "azure-oci-vpn-vcn"
  dns_label      = "azureocivpn"
  freeform_tags  = local.oci_tags
}

# Traffic for Azure goes to the DRG, which holds the IPSec connections.
resource "oci_core_route_table" "vm" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.lab.id
  display_name   = "azure-oci-vpn-rt"
  freeform_tags  = local.oci_tags

  route_rules {
    destination       = var.azure_cidr
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_drg.lab.id
  }

  depends_on = [oci_core_drg_attachment.lab]
}

resource "oci_core_security_list" "vm" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.lab.id
  display_name   = "azure-oci-vpn-sl"
  freeform_tags  = local.oci_tags

  # HTTP and ping from Azure, across the VPN.
  ingress_security_rules {
    protocol = "6"
    source   = var.azure_cidr
    tcp_options {
      min = 80
      max = 80
    }
  }

  ingress_security_rules {
    protocol = "1"
    source   = var.azure_cidr
  }

  # SSH from the bastion, which sits in this subnet.
  ingress_security_rules {
    protocol = "6"
    source   = var.oci_vm_subnet
    tcp_options {
      min = 22
      max = 22
    }
  }

  egress_security_rules {
    protocol    = "all"
    destination = "0.0.0.0/0"
  }
}

resource "oci_core_subnet" "vm" {
  compartment_id             = var.compartment_ocid
  vcn_id                     = oci_core_vcn.lab.id
  cidr_block                 = var.oci_vm_subnet
  display_name               = "azure-oci-vpn-subnet"
  dns_label                  = "vm"
  route_table_id             = oci_core_route_table.vm.id
  security_list_ids          = [oci_core_security_list.vm.id]
  prohibit_public_ip_on_vnic = true
  freeform_tags              = local.oci_tags
}

# ------------------------------------------------------------------------------
# Bastion (SSH to the private VM, port-forwarding sessions only)
# ------------------------------------------------------------------------------

# Bastion names allow letters and digits only, hence no dashes.
resource "oci_bastion_bastion" "lab" {
  bastion_type                 = "STANDARD"
  compartment_id               = var.compartment_ocid
  target_subnet_id             = oci_core_subnet.vm.id
  name                         = "azureocivpnbastion"
  client_cidr_block_allow_list = ["0.0.0.0/0"]
  freeform_tags                = local.oci_tags
}

# One RSA key for both VMs' ubuntu user and for bastion sessions (the
# bastion wants an RSA key).
resource "tls_private_key" "ssh" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "local_file" "ssh_private" {
  content         = tls_private_key.ssh.private_key_openssh
  filename        = "${path.module}/azure-oci-vpn-key.pem"
  file_permission = "0600"
}

resource "local_file" "ssh_public" {
  content         = tls_private_key.ssh.public_key_openssh
  filename        = "${path.module}/azure-oci-vpn-key.pem.pub"
  file_permission = "0644"
}

# ------------------------------------------------------------------------------
# VM
# ------------------------------------------------------------------------------

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_ocid
}

data "oci_core_images" "ubuntu" {
  compartment_id           = var.compartment_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "26.04"
  shape                    = var.oci_shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

resource "oci_core_instance" "vm" {
  compartment_id      = var.compartment_ocid
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  display_name        = "azure-oci-vpn-oci-vm"
  shape               = var.oci_shape
  freeform_tags       = local.oci_tags

  shape_config {
    ocpus         = 1
    memory_in_gbs = 4
  }

  source_details {
    source_type = "image"
    source_id   = data.oci_core_images.ubuntu.images[0].id
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.vm.id
    assign_public_ip = false
  }

  metadata = {
    ssh_authorized_keys = tls_private_key.ssh.public_key_openssh
    user_data = base64encode(templatefile("${path.module}/scripts/web.sh.tpl", {
      cloud = "OCI"
    }))
  }

  # A newer Ubuntu image would otherwise replace the VM on the next apply.
  lifecycle {
    ignore_changes = [source_details]
  }
}
