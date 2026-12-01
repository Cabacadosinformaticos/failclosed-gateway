#!/bin/bash
# Test 18: leak sweep. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# The Proxmox host captures every frame vpn-a and vpn-b put on vmbr0, selected by MAC address so
# IPv6, ARP and LAN traffic are included. Meanwhile the client sends the protocols a leak would
# use (plain DNS to several resolvers, DoT, DoH, HTTP, HTTPS, SMTP, QUIC, NTP, STUN as WebRTC
# does, IPv6), runs a DNS leak test and loads sites. Then the Mullvad tunnel is taken down by
# stopping tailscaled on vpn-b for 45 s and the same probes run again. Every captured frame is
# classified on the host by test18-classify.py: any frame that is not encrypted tunnel traffic,
# Tailscale coordination or a reply to administration counts as a leak.

DIR=$(cd "$(dirname "$0")" && pwd)
# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
MACS="ether src bc:24:11:7b:b6:e5 or ether src bc:24:11:ca:6a:c1"
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }
probes() { python "$(cygpath -w "$DIR/test18-probes.py")" "$1"; }

echo "# $(date -Iseconds) Test 18, leak sweep"
scp -q -i "$KEY" "$DIR/test18-classify.py" $HOST:/tmp/t18-classify.py
r "sudo pct exec 311 -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n[\"IPv4\"]) for r in json.load(sys.stdin)[\"Regions\"].values() for n in r[\"Nodes\"] if n.get(\"IPv4\")]' > /tmp/t18-derp.txt; wc -l < /tmp/t18-derp.txt | sed 's/^/DERP servers in the map: /'"
r "sudo sh -c 'timeout 600 tcpdump -nni vmbr0 -s 128 \"$MACS\" -w /tmp/t18.pcap >/dev/null 2>&1 &'"
sleep 2

echo
echo "## Phase 1: tunnel up"
EXIT_IP=$(curl.exe -sS -m5 https://am.i.mullvad.net/json | grep -oE '"ip":"[^"]+"' | cut -d'"' -f4)
export EXIT_IP
echo "exit address seen by am.i.mullvad.net: $EXIT_IP"
for u in https://ifconfig.me/ip https://api.ipify.org https://ipv4.icanhazip.com; do
  echo "exit address seen by ${u#https://}: $(curl.exe -sS -m5 $u | tr -d '\r\n')"
done
echo "IPv6 address seen by api6.ipify.org: $(curl.exe -sS -m5 https://api6.ipify.org 2>&1 | tr -d '\r\n' | cut -c1-60)"
echo
probes normal
echo
echo "### DNS leak test (bash.ws): resolvers that reached the test domain"
ID=$(curl.exe -sS -m5 https://bash.ws/id)
for i in 1 2 3 4 5 6 7 8 9 10; do ping -n 1 -w 300 "$i.$ID.bash.ws" >/dev/null 2>&1; done
curl.exe -sS -m10 "https://bash.ws/dnsleak/test/$ID?json" | python -c "
import json,sys
for e in json.load(sys.stdin):
    if e['type'] in ('ip', 'dns'):
        print(f\"  {e['type']:<4} {e['ip']:<16} {e.get('country_name','')}, {e.get('asn','')}\")
    elif e['type'] == 'conclusion':
        print('  conclusion:', e['ip'])"
echo
echo "### Sites loaded"
for s in www.publico.pt www.wikipedia.org github.com www.youtube.com www.instagram.com www.tiktok.com www.netflix.com discord.com; do
  printf "  %-22s %s\n" "$s" "$(curl.exe -sS -m10 -o /dev/null -w '%{http_code} %{time_total}s' https://$s/ 2>&1 | head -1)"
done

echo
echo "## Phase 2: Mullvad tunnel down (tailscaled stopped on vpn-b)"
r "sudo pct exec 311 -- sh -c 'touch /run/gw-exitwatch.pause; systemctl stop tailscaled'"
echo "$(date +%T) tailscaled stopped on vpn-b"
sleep 3
probes down
echo "exit address check: $(curl.exe -sS -m5 https://am.i.mullvad.net/json 2>&1 | head -c 80)"
sleep 15
r "sudo pct exec 311 -- sh -c 'systemctl start tailscaled'"
echo "$(date +%T) tailscaled started on vpn-b"

echo
echo "## Phase 3: recovery"
for i in $(seq 1 20); do
  j=$(curl.exe -sS -m3 https://am.i.mullvad.net/json 2>/dev/null)
  if echo "$j" | grep -q '"mullvad_exit_ip":true'; then
    echo "$(date +%T) back through $(echo "$j" | grep -oE '"mullvad_exit_ip_hostname":"[^"]+"' | cut -d'"' -f4)"; break
  fi
  sleep 3
done
r "sudo pct exec 311 -- rm -f /run/gw-exitwatch.pause"
sleep 5

echo
echo "## Capture on vmbr0, classified"
r "sudo pkill -x tcpdump; sleep 1; sudo python3 /tmp/t18-classify.py /tmp/t18.pcap /tmp/t18-derp.txt"
