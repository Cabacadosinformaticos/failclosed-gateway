#!/bin/bash
# Test 19: QUIC through the 1280-byte tunnel, per service. Run on the client (Git Bash) in steps:
#   test19-quic-services.sh start <client-tailscale-ip>   temporary counters on vpn-a
#   test19-quic-services.sh open                          remove the QUIC reject (QUIC allowed)
#   test19-quic-services.sh close                         reload nftables.conf (QUIC rejected again)
#   test19-quic-services.sh report                        print counters per server, remove them
# Between the steps the client uses the services under test. Counters only match that client.
# "toobig_client" keeps only the errors whose quoted datagram was addressed to this client.
# "attempt" counts the client's own QUIC packets per server, "reply" the servers' QUIC packets to
# the client, and "toobig" the ICMP "fragmentation needed" errors vpn-a sends back to a server
# whose datagram does not fit the 1280-byte tailscale0 (DF set, so the datagram is dropped).
# Packet length is not counted directly: UDP GRO forwarding on eth1 merges datagrams before the
# hooks, so "meta length" would see the merged size. IpFragFails is printed as a cross-check.

# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }
A="sudo pct exec 310 --"
TMPF=$(mktemp)

case "$1" in
start)
  C=$2
  IFS=. read -r o1 o2 o3 o4 <<< "$C"
  HEX=$(printf '0x%02x%02x%02x%02x' "$o1" "$o2" "$o3" "$o4")
  cat > /tmp/t19.nft <<EOF
table ip t19 {
    set attempt { type ipv4_addr; size 65535; flags dynamic; counter; }
    set reply { type ipv4_addr; size 65535; flags dynamic; counter; }
    set toobig { type ipv4_addr; size 65535; flags dynamic; counter; }
    set toobig_client { type ipv4_addr; size 65535; flags dynamic; counter; }
    # After conntrack has undone the masquerade (priority -50), so daddr is the client again.
    chain pre {
        type filter hook prerouting priority -50; policy accept;
        iifname "eth1" ip daddr $C udp sport 443 update @reply { ip saddr }
        iifname "tailscale0" ip saddr $C udp dport 443 update @attempt { ip daddr }
    }
    chain out {
        type filter hook output priority -50; policy accept;
        icmp type destination-unreachable icmp code frag-needed update @toobig { ip daddr }
        # Same, only when the quoted datagram was for this client (inner destination address).
        icmp type destination-unreachable icmp code frag-needed @th,192,32 $HEX update @toobig_client { ip daddr }
    }
}
EOF
  scp -q -i "$KEY" /tmp/t19.nft $HOST:/tmp/t19.nft
  r "sudo pct push 310 /tmp/t19.nft /root/t19.nft && $A nft -f /root/t19.nft && echo counters on for $C; $A sh -c 'nstat -az IpFragFails | tail -1'"
  ;;
open)
  r "$A sh -c 'h=\$(nft -a list chain inet gw forward | grep \"udp dport 443 reject\" | grep -oE \"handle [0-9]+\" | cut -d\" \" -f2); nft delete rule inet gw forward handle \$h && echo QUIC allowed'"
  ;;
close)
  r "$A sh -c 'nft -f /etc/nftables.conf && nft list chain inet gw forward | grep -c \"udp dport 443 reject\" | sed \"s/^/QUIC reject rules: /\"'"
  ;;
report)
  r "$A sh -c 'nstat -az IpFragFails | tail -1; for s in attempt reply toobig toobig_client; do echo \"## \$s\"; nft -j list set ip t19 \$s; echo; done; nft delete table ip t19; rm -f /root/t19.nft'" > "$TMPF"
  python - "$(cygpath -w "$TMPF")" <<'EOF'
import json, re, sys, urllib.request
text = open(sys.argv[1]).read()
print(text.splitlines()[0])
org = {}
def owner(ip):
    if ip not in org:
        try:
            org[ip] = urllib.request.urlopen(f"https://ipinfo.io/{ip}/org", timeout=5).read().decode().strip()
        except Exception:
            org[ip] = "?"
    return org[ip]
for block in re.split(r"^## ", text, flags=re.M)[1:]:
    name, body = block.split("\n", 1)
    rows = []
    for item in json.loads(body.strip())["nftables"]:
        for e in item.get("set", {}).get("elem", []) or []:
            el = e["elem"]
            rows.append((el["counter"]["packets"], el["val"]))
    rows.sort(reverse=True)
    total = sum(p for p, _ in rows)
    print(f"\n{name}: {total} packets, {len(rows)} servers")
    by_org = {}
    for p, ip in rows:
        by_org.setdefault(owner(ip), 0)
        by_org[owner(ip)] += p
    for o, p in sorted(by_org.items(), key=lambda x: -x[1])[:10]:
        print(f"  {p:>8}  {o}")
EOF
  rm -f "$TMPF"
  ;;
esac
