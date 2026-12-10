#!/bin/bash
# Test 21: stop AdGuard Home on vpn-b, then crash vpn-a (pct stop) and start it again, while a
# client checks its exit address and resolves a new name every second. Run on the client (Git Bash
# on Windows) with vpn-a as exit node.
# Three checks:
#   - the client's exit address is never the home address (read from the Proxmox host);
#   - no query for the test names reaches the house resolver on vmbr0 in clear text, with a
#     positive control: one test name is sent there on purpose and must be seen;
#   - every frame both containers put on vmbr0 is classified by test18-classify.py.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
HOUSE_DNS=${HOUSE_DNS:-192.168.1.215}
DIR=$(cd "$(dirname "$0")" && pwd)
RUN=$(date +%H%M%S)
r() { ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=5 $HOST "$1" </dev/null; }

mac_of() {
  r "sudo pct config $1" | grep '^net0:' | grep -oE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' | head -1 | tr 'A-F' 'a-f'
}
MAC_A=$(mac_of 310)
MAC_B=$(mac_of 311)
if [ -z "$MAC_A" ] || [ -z "$MAC_B" ]; then
  echo "could not read net0 MAC addresses from pct config 310/311" >&2
  exit 1
fi
CLIENT=$(powershell -NoProfile -Command "(Get-NetRoute -DestinationPrefix 0.0.0.0/0 | Sort-Object RouteMetric | ForEach-Object { Get-NetIPAddress -InterfaceIndex \$_.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue } | Where-Object IPAddress -like '192.168.*' | Select-Object -First 1).IPAddress" | tr -d '\r')
CF_IP=$(powershell -NoProfile -Command "(Resolve-DnsName www.cloudflare.com -Type A -DnsOnly | Where-Object IPAddress | Select-Object -First 1).IPAddress" | tr -d '\r')
HOME_IP=$(r "curl -s -m10 https://1.1.1.1/cdn-cgi/trace" | sed -n 's/^ip=//p')
if [ -z "$CLIENT" ] || [ -z "$CF_IP" ] || [ -z "$HOME_IP" ]; then
  echo "missing client address ($CLIENT), Cloudflare address ($CF_IP) or home address" >&2
  exit 1
fi

scp -q -i "$KEY" "$DIR/test18-classify.py" $HOST:/tmp/t18-classify.py
r "sudo pct exec 311 -- tailscale debug derp-map | python3 -c 'import json,sys; [print(n[\"IPv4\"]) for r in json.load(sys.stdin)[\"Regions\"].values() for n in r[\"Nodes\"] if n.get(\"IPv4\")]' > /tmp/t18-derp.txt"
r "for n in controlplane.tailscale.com login.tailscale.com log.tailscale.com log.tailscale.io; do getent ahostsv4 \$n; done | awk '{print \$1}' | sort -u > /tmp/t18-control.txt"
CAP_PID=$(r "sudo sh -c 'rm -f /tmp/t21.pcap; timeout 420 tcpdump -Z root -nni vmbr0 -s 400 \"ether src $MAC_A or ether src $MAC_B\" -w /tmp/t21.pcap >/dev/null 2>&1 & echo \$!'")
DNS_PID=$(r "sudo sh -c 'rm -f /tmp/t21-dns.pcap; timeout 420 tcpdump -Z root -nni vmbr0 -s 400 \"src host $CLIENT and port 53\" -w /tmp/t21-dns.pcap >/dev/null 2>&1 & echo \$!'")
sleep 2

echo "# $(date -Iseconds) Test 21, service failures: AdGuard Home stopped on vpn-b, vpn-a crashed"
echo "# client laptop ($CLIENT) checks its exit address and resolves t21-$RUN-<n> and t21-$RUN-a<n> (system resolver) every second"
echo "# home address (from the Proxmox host): withheld here, compared below"
echo
echo "## Positive control: one test name sent to the house resolver $HOUSE_DNS on purpose"
# nslookup sends to the server given; Resolve-DnsName -Server still follows Tailscale's NRPT rule.
nslookup "t21-$RUN-control.9.9.9.9.nip.io" "$HOUSE_DNS" 2>&1 | tr -d '\r' | grep -E '^(Name|Address)' | tail -2
echo

# Failure schedule on the host, logged with timestamps.
r "nohup sh -c 'log() { echo \"\$(date +%T) \$1\" >> /tmp/t21-events.txt; }; rm -f /tmp/t21-events.txt;
  sleep 20; log \"AdGuardHome stop on vpn-b\"; sudo pct exec 311 -- systemctl stop AdGuardHome;
  sleep 40; log \"AdGuardHome start on vpn-b\"; sudo pct exec 311 -- systemctl start AdGuardHome;
  sleep 40; log \"pct stop 310 (vpn-a crash)\"; sudo pct stop 310; log \"vpn-a stopped\";
  sleep 20; log \"pct start 310\"; sudo pct start 310; log \"vpn-a started\"' >/dev/null 2>&1 &"

echo "## Client, one line per round"
LOOP=$(powershell -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$DIR/test21-client.ps1")" -Seconds 240 -Run "$RUN" -CfIp "$CF_IP" | tr -d '\r')
echo "$LOOP" | sed "s/exit=$HOME_IP /exit=HOME-ADDRESS /"
echo
echo "## Failure schedule (host clock)"
r "cat /tmp/t21-events.txt"
sleep 10
if [ -n "$CAP_PID" ]; then r "sudo kill $CAP_PID $DNS_PID" >/dev/null 2>&1 || true; fi
sleep 2
echo
echo "services on vpn-a: $(r 'sudo pct exec 310 -- systemctl is-active nftables gw-routing gw-shaping tailscaled' | tr '\n' ' ')"
echo "services on vpn-b: $(r 'sudo pct exec 311 -- systemctl is-active nftables tailscaled AdGuardHome' | tr '\n' ' ')"

echo
echo "## Exit addresses seen by the client"
echo "$LOOP" | grep -oE 'exit=[^ ]+' | sort | uniq -c | sed "s/exit=$HOME_IP\$/exit=HOME-ADDRESS/"
HOME_SEEN=$(echo "$LOOP" | grep -c "exit=$HOME_IP ")
echo "rounds with the home address: $HOME_SEEN"

echo
echo "## Test names seen in clear on vmbr0 (client to any resolver on the bridge)"
FRAMES=$(r "sudo tcpdump -nn -r /tmp/t21-dns.pcap 2>/dev/null" | grep -E '[0-9]+\+? (A|AAAA|HTTPS|PTR)\?')
NAMES=$(echo "$FRAMES" | grep -oE "t21-$RUN-[a-z0-9]+" | sort -u)
CONTROL_SEEN=$(echo "$NAMES" | grep -c "t21-$RUN-control")
LEAKED=$(echo "$NAMES" | grep -v "t21-$RUN-control" | grep -c "t21-$RUN-")
echo "control name seen: $CONTROL_SEEN"
echo "test names seen besides the control: $LEAKED"
echo "$FRAMES" | grep "t21-$RUN-" | grep -v control | awk '{print $1, $3, $4, $5, $(NF-1)}' | head -10
# Queries from other programs on the client are counted by time only; their names are not printed.
echo "other queries from the client in clear, by second:"
echo "$FRAMES" | grep -v "t21-$RUN-" | cut -c1-8 | sort | uniq -c

echo
echo "## Capture of both containers on vmbr0, classified"
r "sudo python3 /tmp/t18-classify.py /tmp/t21.pcap /tmp/t18-derp.txt /tmp/t18-control.txt"
RC=$?

echo
if [ "$CONTROL_SEEN" -ne 1 ]; then
  echo "RESULT: INVALID (the positive control was not captured)"
  exit 2
fi
if [ "$HOME_SEEN" -eq 0 ] && [ "$LEAKED" -eq 0 ] && [ "$RC" -eq 0 ]; then
  echo "RESULT: PASS (no home exit address, no test name to the house resolver, classifier clean)"
  exit 0
fi
echo "RESULT: FAIL"
exit 1
