#!/bin/bash
# ==============================================================================
# apply.sh — build the Azure <-> OCI site-to-site VPN lab
#
# Three phases, each its own terraform apply so the long one stands alone:
#
#   1. Networks and VMs: Azure VNet + VM + the gateway's public IPs, OCI
#      VCN + VM + bastion + DRG. Then waits for both VMs to serve their page.
#   2. Azure VPN gateway (active-active, 20-45 minutes), and meanwhile OCI's
#      CPE objects, IPSec connections and tunnel settings.
#   3. Tunnels and BGP: Azure's local network gateways and connections. Then
#      waits for both tunnels and BGP sessions on both sides.
#
# Then runs validate.sh. Safe to run again: each phase is a terraform apply,
# which changes nothing that is already there.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
./check_env.sh
source ./lab-common.sh

# took START: "<m>m<ss>s" since START (a $SECONDS value).
took() { printf '%dm%02ds' $(((SECONDS - $1) / 60)) $(((SECONDS - $1) % 60)); }

cd 01-vpn
terraform init

# ==============================================================================
# PHASE 1: NETWORKS AND VMS
# ==============================================================================
#
# The VM side goes first because Azure locks the VNet while its VPN gateway
# deploys (see vpn.tf). -compact-warnings keeps Terraform's "resource
# targeting is in effect" warning to one line.
# ==============================================================================

echo "NOTE: Phase 1 of 3: building both networks and both VMs."
start=${SECONDS}

terraform apply -auto-approve -compact-warnings \
  -target=azurerm_linux_virtual_machine.vm \
  -target=azurerm_subnet_network_security_group_association.vm \
  -target=azurerm_subnet.gateway \
  -target=azurerm_public_ip.vpn \
  -target=oci_core_instance.vm \
  -target=oci_bastion_bastion.lab \
  -target=local_file.ssh_private \
  -target=local_file.ssh_public
cd ..

rg=$(tf_out azure_resource_group)
az_vm=$(tf_out azure_vm_name)

# ------------------------------------------------------------------------------
# Wait for the VMs: each startup script writes /opt/azure-oci-vpn/ready once
# the page is up.
# ------------------------------------------------------------------------------

ready='test -f /opt/azure-oci-vpn/ready && echo READY || echo WAITING'

echo "NOTE: Waiting for the Azure VM to serve its page."

for i in $(seq 1 30); do
  if [[ "$(az_run "${rg}" "${az_vm}" "${ready}" 2>/dev/null || true)" == READY* ]]; then
    echo "NOTE: Azure VM is serving its page."
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "ERROR: Azure VM page not ready after about 15 minutes."
    exit 1
  fi
  sleep 10
done

echo "NOTE: Waiting for the OCI VM to serve its page (SSH through OCI Bastion)."

for i in $(seq 1 30); do
  if [[ "$(oci_run "${ready}" 2>/dev/null || true)" == READY* ]]; then
    echo "NOTE: OCI VM is serving its page."
    break
  fi
  if [[ $i -eq 30 ]]; then
    echo "ERROR: OCI VM page not ready after about 5 minutes."
    exit 1
  fi
  sleep 10
done

echo "NOTE: Phase 1 done in $(took "${start}")."

# ==============================================================================
# PHASE 2: AZURE VPN GATEWAY
# ==============================================================================
#
# OCI's side of the VPN only needs Azure's public IPs (phase 1), so it is
# built while the gateway deploys: it takes a few minutes, the gateway 20+.
# ==============================================================================

echo "NOTE: Phase 2 of 3: building the Azure VPN gateway (20-45 minutes)"
echo "NOTE: and, alongside it, OCI's CPE objects and IPSec connections."
start=${SECONDS}

cd 01-vpn
terraform apply -auto-approve -compact-warnings \
  -target=azurerm_virtual_network_gateway.vpn \
  -target=oci_core_ipsec_connection_tunnel_management.azure
cd ..

echo "NOTE: Phase 2 done in $(took "${start}")."

# ==============================================================================
# PHASE 3: TUNNELS AND BGP
# ==============================================================================
#
# Azure's local network gateways and connections, then the wait. Azure
# reports each connection Connected or NotConnected and each BGP peer
# Connected; OCI reports each pair's tunnel UP and its BGP state UP. Only
# the paired tunnels count: the spare ones have no peer and stay down.
# ==============================================================================

echo "NOTE: Phase 3 of 3: connecting the tunnels and starting BGP."
start=${SECONDS}

cd 01-vpn
terraform apply -auto-approve
cd ..

az_vpn=$(tf_json azure_vpn)
oci_vpn=$(tf_json oci_vpn)
pairs=$(jq -r 'keys[]' <<<"${az_vpn}")

echo "NOTE: Waiting for both tunnels and BGP sessions on both sides."

for i in $(seq 1 60); do
  az_up=0 az_bgp=0 oci_up=0 oci_bgp=0
  peers=$(az_bgp_peers)
  for p in ${pairs}; do
    [[ "$(az_conn_status "$(jq -r ".\"$p\".connection" <<<"${az_vpn}")")" == Connected ]] &&
      az_up=$((az_up + 1))
    grep -q "^$(jq -r ".\"$p\".bgp_peer" <<<"${az_vpn}")[[:space:]]Connected" <<<"${peers}" &&
      az_bgp=$((az_bgp + 1))

    t=$(oci_tunnel_json "$(jq -r ".\"$p\".ipsec_id" <<<"${oci_vpn}")" \
      "$(jq -r ".\"$p\".tunnel_id" <<<"${oci_vpn}")")
    [[ "$(jq -r '.data.status' <<<"${t}")" == UP ]] && oci_up=$((oci_up + 1))
    [[ "$(jq -r '.data."bgp-session-info"."bgp-state"' <<<"${t}")" == UP ]] &&
      oci_bgp=$((oci_bgp + 1))
  done

  echo "NOTE: Azure connections ${az_up}/2, Azure BGP ${az_bgp}/2," \
    "OCI tunnels ${oci_up}/2, OCI BGP ${oci_bgp}/2."
  if [[ "${az_up}${az_bgp}${oci_up}${oci_bgp}" == 2222 ]]; then
    break
  fi
  if [[ $i -eq 60 ]]; then
    echo "ERROR: Tunnels and BGP not up after 15 minutes."
    exit 1
  fi
  sleep 15
done

echo "NOTE: Phase 3 done in $(took "${start}")."

# ==============================================================================
# VALIDATE
# ==============================================================================

./validate.sh
