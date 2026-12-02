#!/bin/bash
# Test 18: leak sweep. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# The Proxmox host captures every frame vpn-a and vpn-b put on vmbr0, selected by their MAC
# addresses (read from pct config, so IPv6, ARP and LAN traffic are included). Meanwhile the
# client sends the protocols a leak would use (plain DNS to several resolvers, DoT, DoH, HTTP,
# HTTPS, SMTP, QUIC, NTP, STUN as WebRTC does, IPv6), runs a DNS leak test and loads sites. Then
# the Mullvad tunnel is taken down by stopping tailscaled on vpn-b for 45 s and the same probes
# run again. Every captured frame is classified on the host by test18-classify.py: any frame that
# is not encrypted tunnel traffic, Tailscale coordination, a Tailscale control/log server or a
# reply to administration counts as a leak.
#
# --control adds a positive control before the sweep: three UDP frames to the LAN gateway
# (discard port 9) are deliberately allowed out of
# vpn-a and must be classified as LEAK in its own capture. MACS overrides the whole tcpdump
# filter expression (default: ether src of both containers' net0).

DIR=$(cd "$(dirname "$0")" && pwd)
# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
LAN_GW=${LAN_GW:-192.168.1.1}   # LAN gateway, target of the positive-control frames
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }
probes() { python "$(cygpath -w "$DIR/test18-probes.py")" "$1"; }

CONTROL=0
for arg in "$@"; do
  case "$arg" in
    --control) CONTROL=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

mac_of() {
  r "sudo pct config $1" | grep '^net0:' | grep -oE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' | head -1 | tr 'A-F' 'a-f'
}
if [ -n "${MACS:-}" ]; then
  MAC_FILTER=$MACS
else
  MAC_A=$(mac_of 310)
  MAC_B=$(mac_of 311)
  if [ -z "$MAC_A" ] || [ -z "$MAC_B" ]; then
    echo "could not read net0 MAC addresses from pct config 310/311" >&2
    exit 1
  fi
  MAC_FILTER="ether src $MAC_A or ether src $MAC_B"
fi

CONTROL_FAILED=0
NEED_CONTROL_CLEANUP=0
cleanup() {
  if [ "$NEED_CONTROL_CLEANUP" = 1 ]; then
    r "sudo pct exec 310 -- nft -f /etc/nftables.conf" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT INT TERM

echo "# $(date -Iseconds) Test 18, leak sweep"
echo "capture filter: $MAC_FILTER"
scp -q -i "$KEY" "$DIR/test18-classify.py" $HOST:/tmp/t18-classify.py
r "sudo pct exec 311 -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n[\"IPv4\"]) for r in json.load(sys.stdin)[\"Regions\"].values() for n in r[\"Nodes\"] if n.get(\"IPv4\")]' > /tmp/t18-derp.txt; wc -l < /tmp/t18-derp.txt | sed 's/^/DERP servers in the map: /'"
r "for n in controlplane.tailscale.com login.tailscale.com log.tailscale.com log.tailscale.io; do getent ahostsv4 \$n; done | awk '{print \$1}' | sort -u > /tmp/t18-control.txt; wc -l < /tmp/t18-control.txt | sed 's/^/Tailscale control and log addresses resolved: /'"

if [ "$CONTROL" -eq 1 ]; then
  echo
  echo "## Positive control: a frame allowed out of vpn-a must be classified as LEAK"
  NEED_CONTROL_CLEANUP=1
  HANDLE=$(r "sudo pct exec 310 -- nft insert rule inet gw output oifname eth0 ip daddr $LAN_GW udp dport 9 accept comment \\\"test18-control\\\"; sudo pct exec 310 -- nft -a list chain inet gw output | grep test18-control | grep -oE 'handle [0-9]+' | cut -d' ' -f2 | head -1")
  echo "temporary accept rule handle on vpn-a: ${HANDLE:-none}"
  CPID=$(r "sudo sh -c 'rm -f /tmp/t18-control.pcap; timeout 60 tcpdump -Z root -nni vmbr0 -s 400 \"$MAC_FILTER\" -w /tmp/t18-control.pcap >/dev/null 2>&1 & echo \$!'")
  sleep 2
  r "sudo pct exec 310 -- bash -c 'for i in 1 2 3; do echo test18-control > /dev/udp/$LAN_GW/9; done'" >/dev/null 2>&1 || true
  sleep 3
  if [ -n "$CPID" ]; then r "sudo kill $CPID" >/dev/null 2>&1 || true; fi
  sleep 1
  if [ -n "$HANDLE" ]; then r "sudo pct exec 310 -- nft delete rule inet gw output handle $HANDLE" >/dev/null 2>&1 || true; fi
  # Safety net: reload vpn-a's firewall whether or not the handle was deleted.
  r "sudo pct exec 310 -- nft -f /etc/nftables.conf" >/dev/null 2>&1 || true
  NEED_CONTROL_CLEANUP=0
  sleep 2
  COUT=$(r "sudo python3 /tmp/t18-classify.py /tmp/t18-control.pcap /tmp/t18-derp.txt /tmp/t18-control.txt" || true)
  printf '%s\n' "$COUT"
  N=$(printf '%s\n' "$COUT" | grep -oE 'RESULT: (PASS|FAIL), [0-9]+ leaked frames' | grep -oE '[0-9]+' | head -1)
  N=${N:-0}
  echo "CONTROL: detected $N leaked frames"
  if [ "$N" -eq 0 ]; then
    echo "CONTROL: FAIL, the classifier did not see the allowed frame"
    CONTROL_FAILED=1
  else
    echo "CONTROL: PASS"
  fi
fi

MAIN_PID=$(r "sudo sh -c 'rm -f /tmp/t18.pcap; timeout 600 tcpdump -Z root -nni vmbr0 -s 400 \"$MAC_FILTER\" -w /tmp/t18.pcap >/dev/null 2>&1 & echo \$!'")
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
if [ -n "$MAIN_PID" ]; then r "sudo kill $MAIN_PID" >/dev/null 2>&1 || true; fi
sleep 2
r "sudo python3 /tmp/t18-classify.py /tmp/t18.pcap /tmp/t18-derp.txt /tmp/t18-control.txt"
MAIN_RC=$?
if [ "$CONTROL_FAILED" -ne 0 ] || [ "$MAIN_RC" -ne 0 ]; then
  exit 1
fi
