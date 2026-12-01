#!/bin/bash
# Test 17: Mullvad exit failover and return. Run on the client (Git Bash on Windows) with vpn-a
# as exit node. Simulates a failure of the Lisbon server by dropping vpn-b's WireGuard packets to
# its endpoint, then removes the block. gw-exitwatch runs with GW_RETRY=60 during the test.
# The client logs its public exit every 3 s; a capture on vmbr0 counts packets that are not
# Tailscale transport (UDP 41641/3478 or WireGuard 51820) from either container.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
ENDPOINT=$(ssh -i "$KEY" -o BatchMode=yes $HOST "sudo pct exec 311 -- tailscale status" </dev/null | awk '/exit node; direct/ {for (i=1;i<=NF;i++) if ($i=="direct") print $(i+1)}' | cut -d: -f1 | head -1)
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }

echo "# $(date -Iseconds) Test 17, exit failover; Lisbon WireGuard endpoint $ENDPOINT"
r "sudo pct exec 311 -- sh -c 'mkdir -p /run/systemd/system/gw-exitwatch.service.d; printf \"[Service]\nEnvironment=GW_RETRY=60\n\" > /run/systemd/system/gw-exitwatch.service.d/test.conf; systemctl daemon-reload; systemctl restart gw-exitwatch'"
r "sudo sh -c 'timeout 400 tcpdump -nni vmbr0 \"(src host 192.168.1.24 or src host 192.168.1.25) and not (udp port 41641 or udp port 3478 or udp port 51820 or tcp port 443 or tcp port 80 or arp)\" -w /tmp/t17.pcap >/dev/null 2>&1 &'"
poll() { for i in $(seq 1 $1); do echo "$(date +%T) $(curl.exe -sS -m3 https://am.i.mullvad.net/json 2>/dev/null | grep -oE '"mullvad_exit_ip_hostname":"[^"]+"' | cut -d'"' -f4 || true)"; sleep 3; done; }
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
echo "## capture on vmbr0 (non-transport packets from the containers)"
r "sudo pkill -x tcpdump; sleep 1; echo packets: \$(sudo tcpdump -nnr /tmp/t17.pcap 2>/dev/null | wc -l); sudo tcpdump -nnr /tmp/t17.pcap 2>/dev/null | head -5; sudo rm -f /tmp/t17.pcap"
