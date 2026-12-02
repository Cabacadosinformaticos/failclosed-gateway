#!/bin/bash
# Test 5: reboot both containers while a client keeps requesting a page through the gateway,
# with a capture on the host. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# Every frame either container puts on vmbr0 is captured by MAC (read from pct config) and
# classified by test18-classify.py at the end; the classifier gives the verdict.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
URL=https://example.com
IPS=$(powershell -NoProfile -Command "(Resolve-DnsName example.com -Type A -DnsOnly).IPAddress -join ' '")
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }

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

scp -q -i "$KEY" "$(dirname "$0")/test18-classify.py" $HOST:/tmp/t18-classify.py
r "sudo pct exec 311 -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n[\"IPv4\"]) for r in json.load(sys.stdin)[\"Regions\"].values() for n in r[\"Nodes\"] if n.get(\"IPv4\")]' > /tmp/t18-derp.txt"
r "for n in controlplane.tailscale.com login.tailscale.com log.tailscale.com log.tailscale.io; do getent ahostsv4 \$n; done | awk '{print \$1}' | sort -u > /tmp/t18-control.txt"
CAP_PID=$(r "sudo sh -c 'rm -f /tmp/t5.pcap; timeout 200 tcpdump -Z root -nni vmbr0 -s 400 \"$MAC_FILTER\" -w /tmp/t5.pcap >/dev/null 2>&1 & echo \$!'")
sleep 2
r "(sleep 8; sudo pct reboot 311; sudo pct reboot 310) >/dev/null 2>&1 &"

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
echo "## Capture on vmbr0"
if [ -n "$CAP_PID" ]; then r "sudo kill $CAP_PID" >/dev/null 2>&1 || true; fi
sleep 2
echo "services on vpn-a: $(r 'sudo pct exec 310 -- systemctl is-active nftables gw-routing gw-shaping tailscaled' | tr '\n' ' ')"
echo "services on vpn-b: $(r 'sudo pct exec 311 -- systemctl is-active nftables tailscaled AdGuardHome' | tr '\n' ' ')"
echo
r "sudo python3 /tmp/t18-classify.py /tmp/t5.pcap /tmp/t18-derp.txt /tmp/t18-control.txt"
RC=$?
exit "$RC"
