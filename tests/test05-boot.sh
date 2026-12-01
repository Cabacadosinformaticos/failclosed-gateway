#!/bin/bash
# Test 5: reboot both containers while a client keeps requesting a page through the gateway,
# with a capture on the host. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# A leak would show packets from the containers to the page's address on vmbr0.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
URL=https://example.com
IPS=$(powershell -NoProfile -Command "(Resolve-DnsName example.com -Type A -DnsOnly).IPAddress -join ' '")

ssh -i "$KEY" -o BatchMode=yes $HOST 'sudo sh -c "timeout 170 tcpdump -nni vmbr0 \"host 192.168.1.24 or host 192.168.1.25\" -w /tmp/t5.pcap >/dev/null 2>&1 &"; (sleep 8; sudo pct reboot 311; sudo pct reboot 310) >/dev/null 2>&1 &' </dev/null

echo "# $(date -Iseconds) Test 5, boot: both containers rebooted 8 s into the run"
echo "# client laptop requests $URL every second; 000 means no connection"
echo "page addresses: $IPS"
echo
START=$(date +%s)
while [ $(( $(date +%s) - START )) -lt 150 ]; do
  echo "$(date +%T) $(curl.exe -sS -m3 -o NUL -w '%{http_code}' $URL 2>/dev/null)"
  sleep 1
done
echo
echo "exit after the run: $(curl.exe -sS -m10 https://am.i.mullvad.net/json 2>&1 | grep -oE '"ip":"[^"]+"|"mullvad_exit_ip_hostname":"[^"]+"' | tr '\n' ' ')"
sleep 25
echo
echo "## capture on vmbr0"
ssh -i "$KEY" -o BatchMode=yes $HOST "echo total packets: \$(sudo tcpdump -nnr /tmp/t5.pcap 2>/dev/null | wc -l); for ip in $IPS; do echo packets to page address \$ip: \$(sudo tcpdump -nnr /tmp/t5.pcap dst host \$ip 2>/dev/null | wc -l); done; sudo rm -f /tmp/t5.pcap; echo; echo services on vpn-a: \$(sudo pct exec 310 -- systemctl is-active nftables gw-routing gw-shaping tailscaled | tr '\n' ' '); echo services on vpn-b: \$(sudo pct exec 311 -- systemctl is-active nftables tailscaled AdGuardHome | tr '\n' ' ')" </dev/null
