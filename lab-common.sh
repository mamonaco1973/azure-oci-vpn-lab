# ==============================================================================
# lab-common.sh — helpers sourced by the lab's scripts
#
# Both VMs are private with no internet path, so commands reach them through
# each cloud's own access path:
#
#   az_run    Azure Run Command (RunShellScript) through the VM agent
#   oci_run   SSH through an OCI Bastion port-forwarding session, with the
#             key Terraform made
#
# Each prints the command's standard output only.
# ==============================================================================

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# OCI compartment: OCI_COMPARTMENT_ID if set, else the tenancy (root).
if [[ -z "${OCI_COMPARTMENT_ID:-}" ]]; then
  OCI_COMPARTMENT_ID=$(awk -F'=' '/^tenancy[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' ~/.oci/config)
fi
export TF_VAR_compartment_ocid="${OCI_COMPARTMENT_ID}"

tf_out() { terraform -chdir="${LAB_DIR}/01-vpn" output -raw "$1"; }
tf_json() { terraform -chdir="${LAB_DIR}/01-vpn" output -json "$1"; }

# az_run RESOURCE_GROUP VM SCRIPT
#
# Run Command runs the script under sh, not bash.
az_run() {
  local rg=$1 vm=$2 script=$3 msg err
  # stderr goes to a file: on a terminal az draws a "Running .." spinner there.
  err=$(mktemp)
  if ! msg=$(az vm run-command invoke -g "${rg}" -n "${vm}" \
      --command-id RunShellScript --scripts "${script}" \
      --query "value[0].message" -o tsv 2>"${err}"); then
    cat "${err}" >&2
    rm -f "${err}"
    return 1
  fi
  rm -f "${err}"
  sed -n '/^\[stdout\]/,/^\[stderr\]/p' <<<"${msg}" | sed '1d;$d'
}

# oci_session: prints user@host for an ACTIVE bastion session to the OCI VM,
# reusing the last one (sessions live three hours) or creating a new one.
oci_session() {
  local cache="${LAB_DIR}/01-vpn/.bastion-session" sid="" state
  local bastion vm_ip
  bastion=$(tf_out oci_bastion_id)
  vm_ip=$(tf_out oci_vm_ip)

  [[ -f "${cache}" ]] && sid=$(cat "${cache}")
  if [[ -n "${sid}" ]]; then
    state=$(oci bastion session get --session-id "${sid}" \
      --query 'data."lifecycle-state"' --raw-output 2>/dev/null || true)
    [[ "${state}" == "ACTIVE" ]] || sid=""
  fi

  if [[ -z "${sid}" ]]; then
    sid=$(oci bastion session create --bastion-id "${bastion}" \
      --target-resource-details "{\"sessionType\": \"PORT_FORWARDING\", \"targetResourcePrivateIpAddress\": \"${vm_ip}\", \"targetResourcePort\": 22}" \
      --key-type PUB --ssh-public-key-file "${LAB_DIR}/01-vpn/azure-oci-vpn-key.pem.pub" \
      --session-ttl-in-seconds 10800 --query 'data.id' --raw-output) || return 1
    for _ in $(seq 1 30); do
      state=$(oci bastion session get --session-id "${sid}" \
        --query 'data."lifecycle-state"' --raw-output 2>/dev/null || true)
      [[ "${state}" == "ACTIVE" ]] && break
      sleep 5
    done
    [[ "${state}" == "ACTIVE" ]] || return 1
    echo "${sid}" > "${cache}"
  fi

  echo "${sid}@host.bastion.$(tf_out oci_region).oci.oraclecloud.com"
}

# oci_run SCRIPT
oci_run() {
  local script=$1 proxy key vm_ip err rc=0
  key="${LAB_DIR}/01-vpn/azure-oci-vpn-key.pem"
  vm_ip=$(tf_out oci_vm_ip)
  proxy=$(oci_session) || { echo "ERROR: no bastion session." >&2; return 1; }

  err=$(mktemp)
  ssh -i "${key}" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o LogLevel=ERROR -o ConnectTimeout=20 \
    -o ProxyCommand="ssh -i ${key} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -W %h:%p -p 22 ${proxy}" \
    "ubuntu@${vm_ip}" "${script}" 2>"${err}" || rc=$?
  [[ ${rc} -ne 0 ]] && cat "${err}" >&2
  rm -f "${err}"
  return ${rc}
}

# ------------------------------------------------------------------------------
# Tunnel and BGP state, per pair (used by apply.sh and validate.sh)
# ------------------------------------------------------------------------------

# az_conn_status CONNECTION: Connected, NotConnected, Connecting or Unknown.
az_conn_status() {
  az network vpn-connection show -g "$(tf_out azure_resource_group)" -n "$1" \
    --query connectionStatus -o tsv 2>/dev/null || echo Unknown
}

# az_bgp_peers: "neighbor state" for each Oracle BGP peer the Azure gateway
# has. The gateway's two instances also peer with each other over their
# GatewaySubnet IPs; those are left out.
az_bgp_peers() {
  az network vnet-gateway list-bgp-peer-status -g "$(tf_out azure_resource_group)" \
    -n "$(tf_out azure_gateway)" \
    --query "value[?starts_with(neighbor, '169.254.')].[neighbor, state]" \
    -o tsv 2>/dev/null | sort -u
}

# oci_tunnel_json IPSEC_ID TUNNEL_ID: the tunnel as OCI reports it.
oci_tunnel_json() {
  oci network ip-sec-tunnel get --ipsc-id "$1" --tunnel-id "$2" 2>/dev/null || echo '{}'
}
