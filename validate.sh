#!/bin/bash
# ==============================================================================
# validate.sh — prove the VPN from both clouds
#
#   Tunnels   Azure's status for each connection (Connected) and OCI's IPsec
#             status for each pair's tunnel (UP).
#   BGP       Azure's state for each Oracle BGP peer (Connected) and OCI's
#             BGP state for each pair's tunnel (UP).
#   Routes    what each side learned from the other over BGP.
#   Traffic   from each VM to the other VM's private IP: a ping and an HTTP
#             request, which must answer "Hello from" the other cloud.
#
# Commands run on the VMs through Run Command (Azure) and SSH through OCI
# Bastion (OCI): neither VM has a public IP.
# ==============================================================================

set -euo pipefail

cd "$(dirname "$0")"
source ./lab-common.sh

rg=$(tf_out azure_resource_group)
az_vm=$(tf_out azure_vm_name)
az_ip=$(tf_out azure_vm_ip)
az_gw=$(tf_out azure_gateway)
az_vpn=$(tf_json azure_vpn)
oci_vpn=$(tf_json oci_vpn)
oci_ip=$(tf_out oci_vm_ip)
pairs=$(jq -r 'keys[]' <<<"${az_vpn}")

pass=0
fail=0

row() {
  local check=$1 result=$2 ok=$3
  if [[ "${ok}" == "yes" ]]; then
    pass=$((pass + 1)); printf "%-24s %-36s %s\n" "${check}" "${result}" "PASS"
  else
    fail=$((fail + 1)); printf "%-24s %-36s %s\n" "${check}" "${result}" "FAIL"
  fi
}

echo ""
echo "============================================================"
echo "Azure <-> OCI Site-to-Site VPN Lab - Validation Output"
echo "============================================================"
echo ""
printf "NOTE: %-7s %-14s %s\n" "Azure:" "172.16.0.0/16" "VM ${az_ip}"
printf "NOTE: %-7s %-14s %s\n" "OCI:" "10.0.0.0/16" "VM ${oci_ip}"
echo "NOTE: 2 tunnels, BGP on each."
echo ""
printf "%-24s %-36s %s\n" "Check" "Result" ""
printf "%-24s %-36s %s\n" "-----" "------" ""

# ------------------------------------------------------------------------------
# Tunnels and BGP, both sides
# ------------------------------------------------------------------------------

declare -A oci_tunnel
for p in ${pairs}; do
  oci_tunnel[$p]=$(oci_tunnel_json "$(jq -r ".\"$p\".ipsec_id" <<<"${oci_vpn}")" \
    "$(jq -r ".\"$p\".tunnel_id" <<<"${oci_vpn}")")
done

for p in ${pairs}; do
  s=$(az_conn_status "$(jq -r ".\"$p\".connection" <<<"${az_vpn}")")
  row "Azure connection ${p}" "${s}" "$([[ ${s} == Connected ]] && echo yes)"
done

for p in ${pairs}; do
  s=$(jq -r '.data.status' <<<"${oci_tunnel[$p]}")
  row "OCI tunnel ${p}" "${s}" "$([[ ${s} == UP ]] && echo yes)"
done

# The peer shows once per gateway instance; the paired instance's session
# is the one that counts, so any Connected line for it will do.
peers=$(az_bgp_peers)
for p in ${pairs}; do
  peer=$(jq -r ".\"$p\".bgp_peer" <<<"${az_vpn}")
  if grep -q "^${peer}[[:space:]]Connected" <<<"${peers}"; then
    s=Connected
  else
    s=$(awk -v n="${peer}" '$1 == n {print $2; exit}' <<<"${peers}")
  fi
  row "Azure BGP peer ${p}" "${peer} ${s:-none}" "$([[ ${s} == Connected ]] && echo yes)"
done

for p in ${pairs}; do
  s=$(jq -r '.data."bgp-session-info"."bgp-state"' <<<"${oci_tunnel[$p]}")
  row "OCI BGP session ${p}" "${s}" "$([[ ${s} == UP ]] && echo yes)"
done

# ------------------------------------------------------------------------------
# Routes learned over BGP
# ------------------------------------------------------------------------------

# stderr is dropped: on a terminal az draws a "Running .." spinner there
# while it waits for the gateway's answer.
az_learned=$(az network vnet-gateway list-learned-routes -g "${rg}" -n "${az_gw}" \
  --query "value[?origin=='EBgp'].network" -o tsv 2>/dev/null |
  sort -u | tr '\n' ' ' | sed 's/ $//')
row "Azure learned via BGP" "${az_learned:-nothing}" \
  "$([[ ${az_learned} == *10.0.* ]] && echo yes)"

oci_learned=$(for p in ${pairs}; do
  oci network tunnel-route list-ip-sec-connection \
    --ipsc-id "$(jq -r ".\"$p\".ipsec_id" <<<"${oci_vpn}")" \
    --tunnel-id "$(jq -r ".\"$p\".tunnel_id" <<<"${oci_vpn}")" \
    --advertiser CUSTOMER --all --query 'data[].prefix' 2>/dev/null | jq -r '.[]?'
done | sort -u | tr '\n' ' ' | sed 's/ $//')
row "OCI learned via BGP" "${oci_learned:-nothing}" \
  "$([[ ${oci_learned} == *172.16.0.0/16* ]] && echo yes)"

# ------------------------------------------------------------------------------
# Traffic, both directions
# ------------------------------------------------------------------------------
#
# probe TARGET prints two lines (sh-safe: Run Command uses sh):
#   PING <received>/<sent> <avg ms>
#   HTTP <page text>
# ------------------------------------------------------------------------------

probe() {
  cat <<PROBE
p=\$(ping -c 3 -W 2 $1 2>&1)
rx=\$(echo "\$p" | sed -n 's/.* \([0-9]*\) received.*/\1/p')
avg=\$(echo "\$p" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p')
echo "PING \${rx:-0}/3 \${avg:--}"
echo "HTTP \$(curl -s -m 5 http://$1/ || echo none)"
PROBE
}

check_traffic() {
  local label=$1 out=$2 want=$3
  local ping http rx avg
  ping=$(grep '^PING ' <<<"${out}" || true)
  http=$(grep '^HTTP ' <<<"${out}" | sed 's/^HTTP //' || true)
  rx=$(awk '{print $2}' <<<"${ping}")
  avg=$(awk '{print $3}' <<<"${ping}")

  row "${label} ping" "${rx:-0/3} replies, ${avg:--} ms" \
    "$([[ ${rx:-0} != 0/3 && -n ${rx} ]] && echo yes)"
  row "${label} HTTP" "${http:-no answer}" \
    "$([[ ${http} == "${want}" ]] && echo yes)"
}

az_out=$(az_run "${rg}" "${az_vm}" "$(probe "${oci_ip}")" || true)
check_traffic "Azure -> OCI" "${az_out}" "Hello from OCI"

oci_out=$(oci_run "$(probe "${az_ip}")" || true)
check_traffic "OCI -> Azure" "${oci_out}" "Hello from Azure"

echo ""
if [[ ${fail} -eq 0 ]]; then
  echo "NOTE: All ${pass} checks passed."
else
  echo "ERROR: ${fail} of $((pass + fail)) checks failed."
  exit 1
fi
