#!/bin/bash
# Test 16: an established client flow must not leave through eth0 when the route under it
# changes. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# While a slow download runs through the gateway: remove vpn-b's exit node for 15 s, restore
# it, then restart gw-routing on vpn-a (which deletes and re-adds rule 5300).
# A leak shows as packets from the containers on vmbr0 to the download server or to Quad9.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
MULLVAD=pt-lis-wg-201.mullvad.ts.net
URL="https://proof.ovh.net/files/1Gb.dat"
IPS=$(powershell -NoProfile -Command "(Resolve-DnsName proof.ovh.net -Type A -DnsOnly).IPAddress -join ' '")
FILTER="(host 192.168.1.24 or host 192.168.1.25) and (host 9.9.9.9 or host 149.112.112.112"
for ip in $IPS; do FILTER="$FILTER or host $ip"; done
FILTER="$FILTER)"

echo "# $(date -Iseconds) Test 16, established flow across route changes"
echo "download server addresses: $IPS"
ssh -i "$KEY" -o BatchMode=yes $HOST "sudo sh -c 'timeout 90 tcpdump -nni vmbr0 \"$FILTER\" -w /tmp/t16.pcap >/dev/null 2>&1 &'" </dev/null
sleep 2
curl.exe -sS --limit-rate 400k -m 80 -o NUL -w "download: %{size_download} bytes, exit %{exitcode}\n" "$URL" &
CURL=$!
sleep 10
echo "$(date +%T) vpn-b exit node removed"
ssh -i "$KEY" -o BatchMode=yes $HOST "sudo pct exec 311 -- tailscale set --exit-node=" </dev/null
sleep 15
echo "$(date +%T) vpn-b exit node restored"
ssh -i "$KEY" -o BatchMode=yes $HOST "sudo pct exec 311 -- tailscale set --exit-node=$MULLVAD --exit-node-allow-lan-access=true" </dev/null
sleep 10
echo "$(date +%T) gw-routing restarted on vpn-a"
ssh -i "$KEY" -o BatchMode=yes $HOST "sudo pct exec 310 -- systemctl restart gw-routing" </dev/null
wait $CURL
sleep 5
echo "exit after the run: $(curl.exe -sS -m10 https://am.i.mullvad.net/json 2>&1 | grep -oE '"ip":"[^"]+"|"mullvad_exit_ip":[a-z]+' | tr '\n' ' ')"
ssh -i "$KEY" -o BatchMode=yes $HOST "sleep 60; echo leaked packets on vmbr0: \$(sudo tcpdump -nnr /tmp/t16.pcap 2>/dev/null | wc -l); sudo tcpdump -nnr /tmp/t16.pcap 2>/dev/null | head -5; sudo rm -f /tmp/t16.pcap; for c in 310 311; do echo conntrack on \$c: \$(sudo pct exec \$c -- cat /proc/sys/net/netfilter/nf_conntrack_count); done" </dev/null
