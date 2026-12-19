# ==============================================================================
# THE VPN
# ==============================================================================
#
# Two tunnels, each from one Azure gateway instance to one Oracle headend,
# with a BGP session on each:
#
#   pair  Azure instance  CPE (OCI)   IPSec  Oracle headend  BGP /30
#   1     0 (IP 0)        Azure IP 0  1      A (sorts 1st)   169.254.21.0/30
#   2     1 (IP 1)        Azure IP 1  2      B (sorts 2nd)   169.254.22.0/30
#
# Azure takes .1 of each /30 and Oracle .2.
#
# Build order, which Terraform works out from the references (no loop: Azure
# hands out its public IPs before the gateway exists):
#
#   Azure public IPs (seconds) --> OCI CPE objects --> IPSec connections
#                                  --> Oracle headend IPs --> tunnel settings
#   Oracle headend IPs ----------> Azure local network gateways
#   Azure VPN gateway (20+ minutes) + local network gateways
#                                  --> Azure connections
#
# Every IPSec connection on a DRG gets the same two Oracle headend IPs, A
# and B, and each Azure connection runs on both gateway instances. So each
# side also offers a tunnel nobody configured to match (Azure instance 1 to
# A, instance 0 to B, OCI's second tunnel of each IPSec connection). Those
# stay down by design: OCI leaves them on its own random key and static
# routing.
# ==============================================================================

locals {
  # OCI refuses inside addresses in 169.254.10.0-169.254.19.255; Azure only
  # takes APIPA BGP addresses in 169.254.21.0-169.254.22.255. These /30s
  # suit both.
  pairs = {
    "1" = { index = 0, azure_bgp_ip = "169.254.21.1", oci_bgp_ip = "169.254.21.2" }
    "2" = { index = 1, azure_bgp_ip = "169.254.22.1", oci_bgp_ip = "169.254.22.2" }
  }
}

# One pre-shared key per pair, used on both ends. Letters and digits only:
# OCI rejects most punctuation in a shared secret.
resource "random_password" "psk" {
  for_each = local.pairs
  length   = 32
  special  = false
}

# ==============================================================================
# AZURE VPN GATEWAY: ACTIVE-ACTIVE, BGP
# ==============================================================================
#
# VpnGw1AZ is the smallest zone-redundant SKU; its public IPs must be
# Standard and zone-redundant. Active-active gives the gateway two
# instances, each with its own public IP and its own APIPA BGP address: the
# two "customer" IPs OCI sees.
# ==============================================================================

resource "azurerm_public_ip" "vpn" {
  for_each            = local.pairs
  name                = "azure-oci-vpn-gw-ip-${each.value.index}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
  tags                = local.azure_tags
}

resource "azurerm_virtual_network_gateway" "vpn" {
  name                = "azure-oci-vpn-gw"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.azure_tags

  type          = "Vpn"
  vpn_type      = "RouteBased"
  sku           = var.azure_gateway_sku
  generation    = "Generation1"
  active_active = true
  bgp_enabled   = true

  dynamic "ip_configuration" {
    for_each = local.pairs
    content {
      name                          = "gw-ip-${ip_configuration.value.index}"
      public_ip_address_id          = azurerm_public_ip.vpn[ip_configuration.key].id
      private_ip_address_allocation = "Dynamic"
      subnet_id                     = azurerm_subnet.gateway.id
    }
  }

  bgp_settings {
    asn = var.azure_asn

    dynamic "peering_addresses" {
      for_each = local.pairs
      content {
        ip_configuration_name = "gw-ip-${peering_addresses.value.index}"
        apipa_addresses       = [peering_addresses.value.azure_bgp_ip]
      }
    }
  }

  # While a VPN gateway deploys, Azure holds every other change to its VNet:
  # a NIC or NSG association started alongside it waits the full 20+
  # minutes. Building the VM side first keeps the gateway the only long wait.
  depends_on = [
    azurerm_subnet_network_security_group_association.vm,
    azurerm_linux_virtual_machine.vm,
  ]
}

# ==============================================================================
# OCI: DRG, CPE OBJECTS AND IPSEC CONNECTIONS
# ==============================================================================

resource "oci_core_drg" "lab" {
  compartment_id = var.compartment_ocid
  display_name   = "azure-oci-vpn-drg"
  freeform_tags  = local.oci_tags
}

resource "oci_core_drg_attachment" "lab" {
  drg_id        = oci_core_drg.lab.id
  display_name  = "azure-oci-vpn-drg-vcn"
  freeform_tags = local.oci_tags

  network_details {
    id   = oci_core_vcn.lab.id
    type = "VCN"
  }
}

# OCI's picture of Azure: one CPE per gateway instance's public IP.
resource "oci_core_cpe" "azure" {
  for_each       = local.pairs
  compartment_id = var.compartment_ocid
  display_name   = "azure-oci-vpn-cpe-${each.key}"
  ip_address     = azurerm_public_ip.vpn[each.key].ip_address
  freeform_tags  = local.oci_tags
}

resource "oci_core_ipsec" "azure" {
  for_each       = local.pairs
  compartment_id = var.compartment_ocid
  cpe_id         = oci_core_cpe.azure[each.key].id
  drg_id         = oci_core_drg.lab.id
  display_name   = "azure-oci-vpn-ipsec-${each.key}"
  freeform_tags  = local.oci_tags

  # Required, but only used by a static tunnel. The BGP tunnel ignores it.
  static_routes = [var.azure_cidr]

  depends_on = [oci_core_drg_attachment.lab]
}

data "oci_core_ipsec_connection_tunnels" "azure" {
  for_each = local.pairs
  ipsec_id = oci_core_ipsec.azure[each.key].id
}

locals {
  # Both IPSec connections have tunnels on the same two headends, so pair 1
  # takes the IP that sorts first (A) and pair 2 the other (B): two different
  # Oracle endpoints, as well as two different Azure instances.
  oci_tunnel = {
    for k, d in data.oci_core_ipsec_connection_tunnels.azure : k => [
      for t in d.ip_sec_connection_tunnels : t
      if t.vpn_ip == sort(d.ip_sec_connection_tunnels[*].vpn_ip)[tonumber(k) - 1]
    ][0]
  }
}

# The tunnel this pair uses: BGP to the Azure instance's APIPA address, and
# the same pinned proposal Azure's connection uses (IKEv2, AES-256, SHA-256,
# DH group 14, PFS).
resource "oci_core_ipsec_connection_tunnel_management" "azure" {
  for_each      = local.pairs
  ipsec_id      = oci_core_ipsec.azure[each.key].id
  tunnel_id     = local.oci_tunnel[each.key].id
  display_name  = "azure-oci-vpn-tunnel-${each.key}"
  routing       = "BGP"
  ike_version   = "V2"
  shared_secret = random_password.psk[each.key].result

  bgp_session_info {
    customer_bgp_asn      = var.azure_asn
    customer_interface_ip = "${each.value.azure_bgp_ip}/30"
    oracle_interface_ip   = "${each.value.oci_bgp_ip}/30"
  }

  phase_one_details {
    is_custom_phase_one_config      = true
    custom_encryption_algorithm     = "AES_256_CBC"
    custom_authentication_algorithm = "SHA2_256"
    custom_dh_group                 = "GROUP14"
  }

  phase_two_details {
    is_custom_phase_two_config      = true
    custom_encryption_algorithm     = "AES_256_CBC"
    custom_authentication_algorithm = "HMAC_SHA2_256_128"
    is_pfs_enabled                  = true
    dh_group                        = "GROUP14"
  }
}

# ==============================================================================
# AZURE SIDE OF THE TUNNELS
# ==============================================================================
#
# One local network gateway per Oracle headend: its public IP, plus Oracle's
# ASN and BGP address on that pair's tunnel. No address space: the OCI
# prefixes arrive over BGP.
# ==============================================================================

resource "azurerm_local_network_gateway" "oci" {
  for_each            = local.pairs
  name                = "azure-oci-vpn-lng-oci-${each.key}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  gateway_address     = local.oci_tunnel[each.key].vpn_ip
  tags                = local.azure_tags

  bgp_settings {
    asn                 = var.oci_asn
    bgp_peering_address = each.value.oci_bgp_ip
  }
}

# custom_bgp_addresses picks which APIPA address each gateway instance uses
# on this connection. Both instances try every connection, but OCI only
# accepts the instance whose IP is the pair's CPE, and that instance's
# address is the one in OCI's /30.
resource "azurerm_virtual_network_gateway_connection" "oci" {
  for_each            = local.pairs
  name                = "azure-oci-vpn-conn-${each.key}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = local.azure_tags

  type                       = "IPsec"
  connection_protocol        = "IKEv2"
  virtual_network_gateway_id = azurerm_virtual_network_gateway.vpn.id
  local_network_gateway_id   = azurerm_local_network_gateway.oci[each.key].id
  shared_key                 = random_password.psk[each.key].result
  bgp_enabled                = true

  custom_bgp_addresses {
    primary   = local.pairs["1"].azure_bgp_ip
    secondary = local.pairs["2"].azure_bgp_ip
  }

  ipsec_policy {
    ike_encryption   = "AES256"
    ike_integrity    = "SHA256"
    dh_group         = "DHGroup14"
    ipsec_encryption = "AES256"
    ipsec_integrity  = "SHA256"
    pfs_group        = "PFS2048"
    sa_lifetime      = 3600
  }

  # OCI's settings must be on its tunnel before Azure starts knocking.
  depends_on = [oci_core_ipsec_connection_tunnel_management.azure]
}
