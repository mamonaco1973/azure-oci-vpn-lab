#!/bin/bash
# ==============================================================================
# web.sh — "Hello from <cloud>" on port 80
#
# The VM has no internet path, so nothing is installed: python3's built-in
# file server, already on the Ubuntu image, serves one line of text.
# ==============================================================================

set -euo pipefail

mkdir -p /opt/azure-oci-vpn/www
echo "Hello from ${cloud}" > /opt/azure-oci-vpn/www/index.html

cat > /etc/systemd/system/azure-oci-vpn-web.service <<'UNIT'
[Unit]
Description=VPN lab web page
After=network-online.target

[Service]
ExecStart=/usr/bin/python3 -m http.server 80 --directory /opt/azure-oci-vpn/www
Restart=always

[Install]
WantedBy=multi-user.target
UNIT

# OCI's Ubuntu images ship an iptables policy that rejects everything but
# SSH and ping, so port 80 has to be opened on the VM as well.
if command -v iptables >/dev/null && iptables -S INPUT 2>/dev/null | grep -q REJECT; then
  iptables -I INPUT -p tcp --dport 80 -j ACCEPT
fi

systemctl daemon-reload
systemctl enable --now azure-oci-vpn-web.service

touch /opt/azure-oci-vpn/ready
