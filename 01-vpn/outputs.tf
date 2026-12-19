# ==============================================================================
# OUTPUTS (read by the lab's scripts)
# ==============================================================================

output "azure_resource_group" {
  value = azurerm_resource_group.lab.name
}

output "azure_vm_name" {
  value = azurerm_linux_virtual_machine.vm.name
}

output "azure_vm_ip" {
  value = azurerm_network_interface.vm.private_ip_address
}

output "azure_gateway" {
  value = azurerm_virtual_network_gateway.vpn.name
}

# Per pair: Azure's public IP, connection and the BGP peer (Oracle's side).
output "azure_vpn" {
  value = {
    for k, p in local.pairs : k => {
      gateway_ip = azurerm_public_ip.vpn[k].ip_address
      connection = azurerm_virtual_network_gateway_connection.oci[k].name
      bgp_peer   = p.oci_bgp_ip
    }
  }
}

# Tied to the bastion (the only thing that needs it) so that apply.sh's
# targeted phase 1 writes it: a targeted apply skips outputs that reference
# no targeted resource.
output "oci_region" {
  value = oci_bastion_bastion.lab.id != "" ? var.oci_region : var.oci_region
}

output "oci_vm_ip" {
  value = oci_core_instance.vm.private_ip
}

output "oci_bastion_id" {
  value = oci_bastion_bastion.lab.id
}

# Per pair: OCI IPSec connection and its working tunnel.
output "oci_vpn" {
  value = {
    for k, t in local.oci_tunnel : k => {
      ipsec_id  = oci_core_ipsec.azure[k].id
      tunnel_id = t.id
      tunnel_ip = t.vpn_ip
    }
  }
}
