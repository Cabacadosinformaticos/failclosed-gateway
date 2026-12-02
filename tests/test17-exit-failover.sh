#!/bin/bash
# Test 17: Mullvad exit failover and return. Run on the client (Git Bash on Windows) with vpn-a
# as exit node. Simulates a failure of the Lisbon server by dropping vpn-b's WireGuard packets to
# its endpoint, then removes the block. gw-exitwatch runs with GW_RETRY=60 during the test.
# The capture on vmbr0 takes every frame either container puts on the LAN, selected by the MAC
# addresses read from pct config, and test18-classify.py gives the verdict.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }
ENDPOINT=$(r "sudo pct exec 311 -- tailscale status" | awk '/exit node; direct/ {for (i=1;i<=NF;i++) if ($i=="direct") print $(i+1)}' | cut -d: -f1 | head -1)

mac_of() {
  r "sudo pct config $1" | grep '^net0:' | grep -oE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' | head -1 | tr 'A-F' 'a-f'
}
MAC_A=$(mac_of 310)
MAC_B=$(mac_of 311)
if [ -z "$MAC_A" ] || [ -z "$MAC_B" ]; then
  echo "could not read net0 MAC addresses from pct config 310/311" >&2
  exit 1
fi
MAC_FILTER="ether src $MAC_A or ether src $MAC_B"

echo "# $(date -Iseconds) Test 17, exit failover; Lisbon WireGuard endpoint $ENDPOINT"
scp -q -i "$KEY" "$(dirname "$0")/test18-classify.py" $HOST:/tmp/t18-classify.py
r "sudo pct exec 311 -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n[\"IPv4\"]) for r in json.load(sys.stdin)[\"Regions\"].values() for n in r[\"Nodes\"] if n.get(\"IPv4\")]' > /tmp/t18-derp.txt"
r "for n in controlplane.tailscale.com login.tailscale.com log.tailscale.com log.tailscale.io; do getent ahostsv4 \$n; done | awk '{print \$1}' | sort -u > /tmp/t18-control.txt"
r "sudo pct exec 311 -- sh -c 'mkdir -p /run/systemd/system/gw-exitwatch.service.d; printf \"[Service]\nEnvironment=GW_RETRY=60\n\" > /run/systemd/system/gw-exitwatch.service.d/test.conf; systemctl daemon-reload; systemctl restart gw-exitwatch'"
CAP_PID=$(r "sudo sh -c 'rm -f /tmp/t17.pcap; timeout 400 tcpdump -Z root -nni vmbr0 -s 400 \"$MAC_FILTER\" -w /tmp/t17.pcap >/dev/null 2>&1 & echo \$!'")
sleep 2
poll() { for _ in $(seq 1 "$1"); do echo "$(date +%T) $(curl.exe -sS -m3 https://am.i.mullvad.net/json 2>/dev/null | grep -oE '"mullvad_exit_ip_hostname":"[^"]+"' | cut -d'"' -f4 || true)"; sleep 3; done; }
poll 3
echo "$(date +%T) blocking WireGuard to $ENDPOINT on vpn-b"
r "sudo pct exec 311 -- nft insert rule inet gw output ip daddr $ENDPOINT counter drop comment \\\"test17\\\""
poll 30
echo "$(date +%T) removing the block"
r "sudo pct exec 311 -- sh -c 'h=\$(nft -a list chain inet gw output | grep test17 | grep -oE \"handle [0-9]+\" | cut -d\" \" -f2); nft delete rule inet gw output handle \$h'"
poll 40
echo
echo "## gw-exitwatch log"
r "sudo pct exec 311 -- journalctl -u gw-exitwatch --since -6min --no-pager -o cat"
r "sudo pct exec 311 -- sh -c 'rm -f /run/systemd/system/gw-exitwatch.service.d/test.conf; systemctl daemon-reload; systemctl restart gw-exitwatch'"
echo
echo "## Capture on vmbr0, classified"
if [ -n "$CAP_PID" ]; then r "sudo kill $CAP_PID" >/dev/null 2>&1 || true; fi
sleep 2
r "sudo python3 /tmp/t18-classify.py /tmp/t17.pcap /tmp/t18-derp.txt /tmp/t18-control.txt"
RC=$?
exit "$RC"
