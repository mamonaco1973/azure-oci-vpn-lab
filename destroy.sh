#!/bin/bash
# ==============================================================================
# destroy.sh — tear down the Azure <-> OCI site-to-site VPN lab
#
# Terraform owns everything the lab built on both clouds, so one terraform
# destroy removes it all. A last check lists anything named azure-oci-vpn
# that is still there: the resource group on Azure (everything Azure lives
# in it); the VM, IPSec connections, CPE objects, DRG, VCN and bastion on
# OCI.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
./check_env.sh > /dev/null
source ./lab-common.sh

echo "NOTE: Destroying the Azure <-> OCI site-to-site VPN lab."

# The destroy plan is saved, not printed: it would list every attribute of
# every resource, including the CreatedBy tag OCI puts on each one (the
# account's login).
cd 01-vpn
terraform init
terraform plan -destroy -out=destroy.tfplan > /dev/null
terraform apply destroy.tfplan
rm -f destroy.tfplan .bastion-session
cd ..

# ==============================================================================
# VERIFY
# ==============================================================================

echo "NOTE: Checking for anything the lab left behind."

c="${OCI_COMPARTMENT_ID}"
live='data[?"lifecycle-state"!=`TERMINATED` && "lifecycle-state"!=`DELETED`]'
named="${live} | [?starts_with(\"display-name\", 'azure-oci-vpn')].\"display-name\""

left=$(
  {
    if [[ "$(az group exists -n azure-oci-vpn-rg)" == "true" ]]; then
      echo "azure-oci-vpn-rg"
    fi
    oci compute instance list -c "${c}" --all --query "${named}" | jq -r '.[]?'
    oci network ip-sec-connection list -c "${c}" --all --query "${named}" | jq -r '.[]?'
    oci network cpe list -c "${c}" --all --query "data[?starts_with(\"display-name\", 'azure-oci-vpn')].\"display-name\"" | jq -r '.[]?'
    oci network drg list -c "${c}" --all --query "${named}" | jq -r '.[]?'
    oci network vcn list -c "${c}" --all --query "${named}" | jq -r '.[]?'
    oci bastion bastion list -c "${c}" --all --query "data[?name=='azureocivpnbastion' && \"lifecycle-state\"!='DELETED'].name" | jq -r '.[]?'
  } 2>/dev/null | tr '\t' '\n' | sed '/^$/d'
)

if [[ -n "${left}" ]]; then
  echo "ERROR: Still present:"
  sed 's/^/       /' <<<"${left}"
  exit 1
fi

echo "NOTE: Teardown complete."
