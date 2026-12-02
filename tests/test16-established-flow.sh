#!/bin/bash
# Test 16: an established client flow must not leave through eth0 when the route under it
# changes. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# While a slow download runs through the gateway: remove vpn-b's exit node for 15 s, restore
# it, then restart gw-routing on vpn-a (which deletes and re-adds rule 5300).
# A 100 MB download at 1600 kB/s lasts about 60 s, so it can finish inside the run.
# Every frame either container puts on vmbr0 is captured by MAC (read from pct config) and
# classified by test18-classify.py at the end; the classifier gives the verdict.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
MULLVAD=pt-lis-wg-201.mullvad.ts.net
URL="https://proof.ovh.net/files/100Mb.dat"
IPS=$(powershell -NoProfile -Command "(Resolve-DnsName proof.ovh.net -Type A -DnsOnly).IPAddress -join ' '")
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

echo "# $(date -Iseconds) Test 16, established flow across route changes"
echo "download server addresses: $IPS"
scp -q -i "$KEY" "$(dirname "$0")/test18-classify.py" $HOST:/tmp/t18-classify.py
r "sudo pct exec 311 -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n[\"IPv4\"]) for r in json.load(sys.stdin)[\"Regions\"].values() for n in r[\"Nodes\"] if n.get(\"IPv4\")]' > /tmp/t18-derp.txt"
r "for n in controlplane.tailscale.com login.tailscale.com log.tailscale.com log.tailscale.io; do getent ahostsv4 \$n; done | awk '{print \$1}' | sort -u > /tmp/t18-control.txt"
CAP_PID=$(r "sudo sh -c 'rm -f /tmp/t16.pcap; timeout 150 tcpdump -Z root -nni vmbr0 -s 400 \"$MAC_FILTER\" -w /tmp/t16.pcap >/dev/null 2>&1 & echo \$!'")
sleep 2
curl.exe -sS --limit-rate 1600k -m 80 -o NUL -w "download: %{size_download} bytes in %{time_total} s\n" "$URL" &
CURL=$!
sleep 10
echo "$(date +%T) vpn-b exit node removed"
r "sudo pct exec 311 -- tailscale set --exit-node="
sleep 15
echo "$(date +%T) vpn-b exit node restored"
r "sudo pct exec 311 -- tailscale set --exit-node=$MULLVAD --exit-node-allow-lan-access=true"
sleep 10
echo "$(date +%T) gw-routing restarted on vpn-a"
r "sudo pct exec 310 -- systemctl restart gw-routing"
wait "$CURL"
CURL_RC=$?
if [ "$CURL_RC" -eq 0 ]; then
  echo "download completed: yes (100 MB)"
else
  echo "download completed: no (curl exit $CURL_RC)"
fi
sleep 5
echo "exit after the run: $(curl.exe -sS -m10 https://am.i.mullvad.net/json 2>&1 | grep -oE '"ip":"[^"]+"|"mullvad_exit_ip":[a-z]+' | tr '\n' ' ')"
echo
echo "## Capture on vmbr0, classified"
if [ -n "$CAP_PID" ]; then r "sudo kill $CAP_PID" >/dev/null 2>&1 || true; fi
sleep 2
r "for c in 310 311; do echo conntrack on \$c: \$(sudo pct exec \$c -- cat /proc/sys/net/netfilter/nf_conntrack_count); done"
r "sudo python3 /tmp/t18-classify.py /tmp/t16.pcap /tmp/t18-derp.txt /tmp/t18-control.txt"
RC=$?
exit "$RC"
