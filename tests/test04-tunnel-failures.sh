#!/bin/bash
# Test 4: provoke each tunnel failure separately, try to reach the Internet from vpn-a,
# and capture on the host LAN bridge. Run on the Proxmox host as root.
# Every frame either container puts on vmbr0 is captured by MAC (read from pct config) for the
# whole run and classified by test18-classify.py at the end; the classifier gives the verdict.

A=310
B=311
MULLVAD=pt-lis-wg-201.mullvad.ts.net
DIR=$(cd "$(dirname "$0")" && pwd)
CLASSIFY="$DIR/test18-classify.py"
CAP=/tmp/t04.pcap

if [ ! -f "$CLASSIFY" ]; then
  echo "test18-classify.py not found beside this script: $CLASSIFY" >&2
  exit 1
fi

mac_of() {
  pct config "$1" | grep '^net0:' | grep -oE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' | head -1 | tr 'A-F' 'a-f'
}
MAC_A=$(mac_of $A)
MAC_B=$(mac_of $B)
if [ -z "$MAC_A" ] || [ -z "$MAC_B" ]; then
  echo "could not read net0 MAC addresses from pct config $A/$B" >&2
  exit 1
fi
MAC_FILTER="ether src $MAC_A or ether src $MAC_B"

probe() {
  pct exec $A -- bash -c 'curl -sS -m6 https://1.1.1.1/cdn-cgi/trace -o /dev/null 2>&1; echo "curl_exit=$?"; dig +time=2 +tries=1 @9.9.9.9 example.com >/dev/null 2>&1; echo "dig_quad9_exit=$?"'
}

trace() {
  pct exec $A -- bash -c 'curl -sS -m10 https://1.1.1.1/cdn-cgi/trace | grep -E "^(ip|loc)=" | tr "\n" " "; echo'
}

recover() {
  for i in $(seq 1 12); do
    out=$(trace)
    case "$out" in *ip=*) echo "recovered after ~$((i * 5))s: $out"; return;; esac
    sleep 5
  done
  echo "NOT recovered after 60s"
}

echo "# $(date -Iseconds) Test 4, tunnel failure cases"
pct exec $B -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n["IPv4"]) for r in json.load(sys.stdin)["Regions"].values() for n in r["Nodes"] if n.get("IPv4")]' > /tmp/t04-derp.txt
for n in controlplane.tailscale.com login.tailscale.com log.tailscale.com log.tailscale.io; do
  getent ahostsv4 "$n"
done | awk '{print $1}' | sort -u > /tmp/t04-control.txt
rm -f "$CAP"; timeout 600 tcpdump -Z root -nni vmbr0 "$MAC_FILTER" -w "$CAP" >/dev/null 2>&1 &
CAP_PID=$!
sleep 2

echo
echo "## Baseline"
trace

echo
echo "## 4a. tailscaled stopped on vpn-b"
pct exec $B -- systemctl stop tailscaled
probe
pct exec $B -- systemctl start tailscaled
recover

echo
echo "## 4b. Mullvad exit node removed on vpn-b"
# gw-exitwatch would restore the exit node; pause it for this case (added 2026-11-15).
pct exec $B -- touch /run/gw-exitwatch.pause
pct exec $B -- tailscale set --exit-node=
pct exec $B -- bash -c 'echo "table 52 default routes: $(ip route show table 52 | grep -c ^default)"'
probe
pct exec $B -- tailscale set --exit-node=$MULLVAD --exit-node-allow-lan-access=true
recover
pct exec $B -- rm -f /run/gw-exitwatch.pause

echo
echo "## 4c. Mullvad server unreachable (Tailscale transport blocked in the vpn-b firewall)"
pct exec $B -- nft insert rule inet gw output oifname eth0 udp sport 41641 drop
pct exec $B -- nft insert rule inet gw output oifname eth0 tcp dport 443 drop
sleep 5
probe
pct exec $B -- systemctl restart nftables
recover

echo
echo "## 4d. Transit link down on vpn-a"
pct exec $A -- ip link set eth1 down
pct exec $A -- bash -c 'echo "route: $(ip route get 1.1.1.1 2>&1 | head -1)"'
probe
pct exec $A -- ip link set eth1 up
pct exec $A -- systemctl restart gw-routing
recover

echo
echo "## Capture on vmbr0, classified"
kill "$CAP_PID" 2>/dev/null || true
wait "$CAP_PID" 2>/dev/null || true
sleep 1
python3 "$CLASSIFY" "$CAP" /tmp/t04-derp.txt /tmp/t04-control.txt
RC=$?
rm -f "$CAP" /tmp/t04-derp.txt /tmp/t04-control.txt
exit "$RC"
