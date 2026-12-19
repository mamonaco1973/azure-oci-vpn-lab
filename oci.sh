#!/bin/bash
# ==============================================================================
# oci.sh — curl the Azure VM from the OCI VM, across the VPN
#
# The command runs on the OCI VM over SSH through an OCI Bastion session (the
# VM has no public IP). The answer comes from the Azure VM's private IP.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
source ./lab-common.sh

az_ip=$(tf_out azure_vm_ip)
oci_ip=$(tf_out oci_vm_ip)

echo "NOTE: Azure VM instance is ${az_ip}."
echo "NOTE: OCI VM instance is ${oci_ip}."
echo "NOTE: On the OCI VM instance: curl http://${az_ip}/"
echo ""

oci_run "curl -s -m 5 http://${az_ip}/ || echo 'ERROR: no answer from ${az_ip}'" |
  sed '/^$/d'
