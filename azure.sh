#!/bin/bash
# ==============================================================================
# azure.sh — curl the OCI VM from the Azure VM, across the VPN
#
# The command runs on the Azure VM through Azure Run Command (the VM has no
# public IP). The answer comes from the OCI VM's private IP.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
source ./lab-common.sh

az_ip=$(tf_out azure_vm_ip)
oci_ip=$(tf_out oci_vm_ip)

echo "NOTE: Azure VM instance is ${az_ip}."
echo "NOTE: OCI VM instance is ${oci_ip}."
echo "NOTE: On the Azure VM instance: curl http://${oci_ip}/"
echo ""

az_run "$(tf_out azure_resource_group)" "$(tf_out azure_vm_name)" \
  "curl -s -m 5 http://${oci_ip}/ || echo 'ERROR: no answer from ${oci_ip}'" |
  sed '/^$/d'
