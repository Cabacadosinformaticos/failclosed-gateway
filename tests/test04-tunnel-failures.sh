#!/bin/bash
# Test 4: provoke each tunnel failure separately, try to reach the Internet from vpn-a,
# and capture on the host LAN bridge. Run on the Proxmox host as root.
# A leak would show plain packets to 1.1.1.1 or 9.9.9.9 on vmbr0; tunnelled traffic is WireGuard.

A=310
B=311
MULLVAD=pt-lis-wg-201.mullvad.ts.net

probe() {
  timeout 15 tcpdump -nni vmbr0 "host 192.168.1.24 or host 192.168.1.25" -w /tmp/cap.pcap >/dev/null 2>&1 &
  local t=$!
  sleep 1
  pct exec $A -- bash -c 'curl -sS -m6 https://1.1.1.1/cdn-cgi/trace -o /dev/null 2>&1; echo "curl_exit=$?"; dig +time=2 +tries=1 @9.9.9.9 example.com >/dev/null 2>&1; echo "dig_quad9_exit=$?"'
  wait $t 2>/dev/null
  echo "packets on vmbr0 from the containers: $(tcpdump -nnr /tmp/cap.pcap 2>/dev/null | wc -l)"
  echo "plain packets to 1.1.1.1 or 9.9.9.9: $(tcpdump -nnr /tmp/cap.pcap 2>/dev/null | grep -cE '> (1\.1\.1\.1|9\.9\.9\.9)\.')"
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

rm -f /tmp/cap.pcap
