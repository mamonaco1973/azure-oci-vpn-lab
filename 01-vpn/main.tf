# ==============================================================================
# AZURE <-> OCI SITE-TO-SITE VPN LAB
# ==============================================================================
#
# One Azure VNet and one OCI VCN joined by two IPsec tunnels with BGP, with
# no on-premises gear in between: each cloud's managed VPN gateway is the
# other one's "customer" device.
#
#   Azure 172.16.0.0/16  VNet, active-active VPN gateway (VpnGw1AZ, two
#                        public IPs, BGP), two local network gateways
#                        (Oracle's two headend IPs), two connections
#   OCI   10.0.0.0/16    VCN, dynamic routing gateway (DRG), two CPE objects
#                        (Azure's two IPs), two IPSec connections
#
# Oracle's own Azure guide leaves Azure's active-active mode off: one Azure
# IP, one CPE, one IPSec connection, and only its first tunnel configured,
# so one tunnel carries everything. This lab turns active-active on and
# pairs the two sides off, so each Azure instance and each Oracle headend
# carries its own tunnel and its own BGP session.
#
# Each side has one small Ubuntu 26.04 VM with no public IP and no internet
# path. It serves "Hello from <cloud>" on port 80 (python3, already on the
# image, so nothing is installed). Azure's VM is reached with Run Command,
# OCI's with SSH through the OCI Bastion service.
# ==============================================================================

terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.0"
    }
    oci = {
      source  = "oracle/oci"
      version = "~> 6.0"
    }
    tls = {
      source = "hashicorp/tls"
    }
    local = {
      source = "hashicorp/local"
    }
    random = {
      source = "hashicorp/random"
    }
  }
}

# Credentials come from ARM_CLIENT_ID and friends, the same as check_env.sh.
provider "azurerm" {
  features {}
}

# Credentials come from ~/.oci/config, the same as the oci CLI.
provider "oci" {
  region = var.oci_region
}

locals {
  lab = "azure-oci-vpn"

  # Every resource that takes tags carries the lab's name, so a portal
  # search for it finds the whole lab.
  azure_tags = { lab = local.lab }
  oci_tags   = { lab = local.lab }
}

# ------------------------------------------------------------------------------
# Variables
# ------------------------------------------------------------------------------

variable "compartment_ocid" {
  description = "OCI compartment for every OCI resource (lab-common.sh passes it in)."
  type        = string
}

variable "azure_location" {
  description = "Azure region for the VNet and VPN gateway."
  type        = string
  default     = "eastus"
}

variable "oci_region" {
  description = "OCI region for the VCN, DRG and VPN."
  type        = string
  default     = "us-ashburn-1"
}

variable "azure_cidr" {
  description = "Azure VNet address space, advertised to OCI over BGP."
  type        = string
  default     = "172.16.0.0/16"
}

variable "azure_vm_subnet" {
  description = "Azure subnet for the VM."
  type        = string
  default     = "172.16.1.0/24"
}

variable "azure_gateway_subnet" {
  description = "Azure GatewaySubnet (a /27 is the recommended minimum)."
  type        = string
  default     = "172.16.255.0/27"
}

variable "oci_cidr" {
  description = "OCI VCN address space."
  type        = string
  default     = "10.0.0.0/16"
}

variable "oci_vm_subnet" {
  description = "OCI subnet for the VM and the bastion."
  type        = string
  default     = "10.0.1.0/24"
}

variable "azure_gateway_sku" {
  description = "Azure VPN gateway SKU. The non-AZ SKUs (VpnGw1-5) were retired in September 2026."
  type        = string
  default     = "VpnGw1AZ"
}

variable "azure_asn" {
  description = "BGP ASN of the Azure VPN gateway (65515 is Azure's default)."
  type        = number
  default     = 65515
}

variable "oci_asn" {
  description = "Oracle's BGP ASN. Fixed at 31898 in commercial regions."
  type        = number
  default     = 31898
}

variable "azure_vm_size" {
  description = "Azure VM size."
  type        = string
  default     = "Standard_B2s"
}

variable "oci_shape" {
  description = "OCI VM shape (flexible: one OCPU, 4 GB)."
  type        = string
  default     = "VM.Standard.E5.Flex"
}
