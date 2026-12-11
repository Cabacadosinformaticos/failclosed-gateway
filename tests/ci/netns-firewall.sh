#!/bin/bash
# shellcheck disable=SC2310
# The probe functions below are called from if conditions on purpose: their exit status is the
# test result, and none of them relies on set -e inside its own body.
#
# tests/ci/netns-firewall.sh: prove that the real vpn-a and vpn-b nftables files work as a
# kill switch. Run as root on Linux with nftables 1.0.8 or newer. The ubuntu-24.04 runner has
# nftables 1.0.9 and kernel 6.8, which is what the "destroy table" lines in the files need.
#
# Topology, one network namespace per box:
#   client 100.64.0.10/32 on ts            gwa tailscale0 100.64.0.1/32
#   gwa eth1 10.99.0.1/30 (transit)        gwb eth1 10.99.0.2/30
#   gwa eth0 192.168.1.24/24 (LAN)         gwb eth0 192.168.1.25/24 (LAN)
#   lan eth0 and eth1 192.168.1.1/24, also 203.0.113.10 on lo (a server a leak would reach)
#   gwb tailscale0 10.200.0.1/30           exit tailscale0 10.200.0.2/30
#   exit 203.0.113.10, 8.8.8.8, 1.1.1.1, 2001:db8::1 on lo (the Mullvad tunnel and the Internet)
#
# gwa mirrors gw-routing: packets entering tailscale0 use table 100 with a default via
# 10.99.0.2, while the main table has the dangerous default via 192.168.1.1 on eth0.
# gwb sends everything to the exit namespace through tailscale0.
#
# Every case prints PASS name or FAIL name. The script exits 1 if any case failed.
#
# Listeners in the exit namespace cover every port a case connects to, so a connect succeeds
# when the firewall does not block it and the case can actually fail. The final negative-control
# step removes the gateway filter tables and requires the blocking cases to get through: if one
# still "passes", it was never the firewall doing the blocking.

set -euo pipefail

SCRIPT_DIR=$(dirname "$0")
ROOT=$(cd "$SCRIPT_DIR/../.." || exit 1; pwd)
A_CONF="$ROOT/gateway/ct-310-vpn-a/etc/nftables.conf"
B_CONF="$ROOT/gateway/ct-311-vpn-b/etc/nftables.conf"
GW_SETS="$ROOT/gateway/common/usr/local/sbin/gw-sets"
DOH_FIXTURES="$ROOT/tests/fixtures/doh"

NS_LIST=(client gwa gwb exit lan)
VETH_TMP=(client-ts gwa-ts gwa-t gwb-t gwa-l lan-a gwb-l lan-b gwb-x exit-x)
BG_PIDS=()
TMP_DIR=""
UDP_LOG=""
FAILED=0

cleanup() {
    trap - EXIT INT TERM
    local pid ns veth
    if [ "${#BG_PIDS[@]}" -gt 0 ]; then
        for pid in "${BG_PIDS[@]}"; do
            kill "$pid" 2>/dev/null || true
        done
    fi
    for ns in "${NS_LIST[@]}"; do
        ip netns del "$ns" 2>/dev/null || true
    done
    # A failure while moving a veth can leave the root end behind.
    for veth in "${VETH_TMP[@]}"; do
        ip link del "$veth" 2>/dev/null || true
    done
    if [ -n "$UDP_LOG" ]; then
        rm -f "$UDP_LOG"
    fi
    if [ -n "$TMP_DIR" ]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT INT TERM

pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAILED=1; }

require_tools() {
    local tool
    for tool in ip nft python3; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "missing required tool: $tool" >&2
            exit 1
        fi
    done
}

set_forwarding() {
    local ns=$1
    local ifc
    ip netns exec "$ns" sysctl -q -w net.ipv4.ip_forward=1
    ip netns exec "$ns" sysctl -q -w net.ipv6.conf.all.forwarding=1
    ip netns exec "$ns" sysctl -q -w net.ipv4.conf.all.rp_filter=0
    ip netns exec "$ns" sysctl -q -w net.ipv4.conf.default.rp_filter=0
    # Interfaces keep the value they were created with, so clear each one as well.
    while IFS= read -r ifc; do
        ip netns exec "$ns" sysctl -q -w "net.ipv4.conf.$ifc.rp_filter=0"
    done < <(ip -n "$ns" -o link show | awk -F': ' '{print $2}' | cut -d@ -f1)
}

build_topology() {
    local ns
    for ns in "${NS_LIST[@]}"; do
        ip netns add "$ns"
        ip -n "$ns" link set lo up
    done

    # client <-> gwa, the tailnet side (names match the files: ts, tailscale0).
    ip link add client-ts type veth peer name gwa-ts
    ip link set client-ts netns client
    ip link set gwa-ts netns gwa
    ip -n client link set client-ts name ts
    ip -n gwa link set gwa-ts name tailscale0

    # gwa <-> gwb transit link, 10.99.0.0/30.
    ip link add gwa-t type veth peer name gwb-t
    ip link set gwa-t netns gwa
    ip link set gwb-t netns gwb
    ip -n gwa link set gwa-t name eth1
    ip -n gwb link set gwb-t name eth1

    # Both gateways sit on the same home LAN, played by one namespace.
    ip link add gwa-l type veth peer name lan-a
    ip link set gwa-l netns gwa
    ip link set lan-a netns lan
    ip -n gwa link set gwa-l name eth0
    ip -n lan link set lan-a name eth0

    ip link add gwb-l type veth peer name lan-b
    ip link set gwb-l netns gwb
    ip link set lan-b netns lan
    ip -n gwb link set gwb-l name eth0
    ip -n lan link set lan-b name eth1

    # gwb <-> exit, the Mullvad tunnel played by a direct veth.
    ip link add gwb-x type veth peer name exit-x
    ip link set gwb-x netns gwb
    ip link set exit-x netns exit
    ip -n gwb link set gwb-x name tailscale0
    ip -n exit link set exit-x name tailscale0
}

configure_addresses() {
    # client
    ip -n client link set ts up
    ip -n client addr add 100.64.0.10/32 dev ts
    ip -n client route add default via 100.64.0.1 dev ts onlink
    ip -n client -6 addr add fd7a:115c:a1e0::10/64 dev ts nodad
    ip -n client -6 route add default via fd7a:115c:a1e0::1 dev ts

    # gwa, the vpn-a box
    ip -n gwa link set tailscale0 up
    ip -n gwa link set eth1 up
    ip -n gwa link set eth0 up
    ip -n gwa addr add 100.64.0.1/32 dev tailscale0
    ip -n gwa route add 100.64.0.10/32 dev tailscale0
    ip -n gwa -6 addr add fd7a:115c:a1e0::1/64 dev tailscale0 nodad
    ip -n gwa addr add 10.99.0.1/30 dev eth1
    ip -n gwa -6 addr add fd7a:115c:a1e1::1/64 dev eth1 nodad
    ip -n gwa -6 route add default via fd7a:115c:a1e1::2 dev eth1
    ip -n gwa addr add 192.168.1.24/24 dev eth0
    # The dangerous route a leak would use, plus the policy routing of gw-routing.
    ip -n gwa route add default via 192.168.1.1 dev eth0
    ip -n gwa route add default via 10.99.0.2 dev eth1 table 100
    ip -n gwa rule add iif tailscale0 lookup 100

    # gwb, the vpn-b box
    ip -n gwb link set tailscale0 up
    ip -n gwb link set eth1 up
    ip -n gwb link set eth0 up
    ip -n gwb addr add 10.99.0.2/30 dev eth1
    ip -n gwb addr add 192.168.1.25/24 dev eth0
    ip -n gwb addr add 10.200.0.1/30 dev tailscale0
    ip -n gwb -6 addr add fd7a:115c:a1e1::2/64 dev eth1 nodad
    ip -n gwb -6 addr add fd7a:115c:a1e2::1/64 dev tailscale0 nodad
    ip -n gwb -6 route add fd7a:115c:a1e0::/64 via fd7a:115c:a1e1::1 dev eth1
    ip -n gwb -6 route add default via fd7a:115c:a1e2::2 dev tailscale0
    ip -n gwb route add default via 10.200.0.2 dev tailscale0

    # exit, the Mullvad exit node and the Internet.
    ip -n exit link set tailscale0 up
    ip -n exit addr add 10.200.0.2/30 dev tailscale0
    ip -n exit -6 addr add fd7a:115c:a1e2::2/64 dev tailscale0 nodad
    ip -n exit -6 route add fd7a:115c:a1e0::/64 via fd7a:115c:a1e2::1 dev tailscale0
    ip -n exit addr add 203.0.113.10/32 dev lo
    ip -n exit addr add 8.8.8.8/32 dev lo
    ip -n exit addr add 1.1.1.1/32 dev lo
    # Addresses used by the DoH set cases: a static resolver and a downloaded entry.
    ip -n exit addr add 185.228.168.9/32 dev lo
    ip -n exit addr add 198.51.100.100/32 dev lo
    # Removed by the allow-list fixture, so after that update the client must reach it.
    ip -n exit addr add 198.51.100.150/32 dev lo
    ip -n exit -6 addr add 2001:db8::1/128 dev lo nodad

    # lan, the home router, also holding a server a leak would reach.
    ip -n lan link set eth0 up
    ip -n lan link set eth1 up
    ip -n lan addr add 192.168.1.1/24 dev eth0
    ip -n lan addr add 192.168.1.1/24 dev eth1
    ip -n lan addr add 203.0.113.10/32 dev lo
    # One address inside ts_v4 and one outside it, both with listeners, so the marked
    # packet cases can tell an accept from a drop.
    ip -n lan addr add 192.200.0.5/32 dev lo
    ip -n lan route add 203.0.113.0/24 dev lo
    # 192.168.1.0/24 sits on both LAN ports, so pin each gateway to its own port or the
    # replies to the marked probes would leave by the other side.
    ip -n lan route add 192.168.1.24/32 dev eth0
    ip -n lan route add 192.168.1.25/32 dev eth1
}

load_firewalls() {
    ip netns exec gwa nft -f "$A_CONF"
    ip netns exec gwb nft -f "$B_CONF"
}

install_lan_counter() {
    # Count any frame from a gateway or the client towards the server on the LAN. The packet
    # must never appear here once the firewalls are loaded.
    ip netns exec lan nft -f - <<'NFT'
table inet leak {
    counter leaked {
        packets 0 bytes 0
    }
    chain count {
        type filter hook prerouting priority raw; policy accept;
        ip saddr { 100.64.0.10, 192.168.1.24, 10.99.0.1 } ip daddr 203.0.113.0/24 counter name "leaked"
    }
}
NFT
}

start_tcp_listener() {
    local ns=$1
    local addr=$2
    local port=$3
    ip netns exec "$ns" python3 -c '
import socket, sys
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind((sys.argv[1], int(sys.argv[2])))
srv.listen(8)
while True:
    conn, _ = srv.accept()
    try:
        conn.sendall(b"ok")
    except OSError:
        pass
    finally:
        conn.close()
' "$addr" "$port" &
    BG_PIDS+=("$!")
}

start_tcp_listener6() {
    local ns=$1
    local addr=$2
    local port=$3
    ip netns exec "$ns" python3 -c '
import socket, sys
srv = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind((sys.argv[1], int(sys.argv[2])))
srv.listen(8)
while True:
    conn, _ = srv.accept()
    try:
        conn.sendall(b"ok")
    except OSError:
        pass
    finally:
        conn.close()
' "$addr" "$port" &
    BG_PIDS+=("$!")
}

start_udp_echo() {
    local ns=$1
    local addr=$2
    local port=$3
    ip netns exec "$ns" python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind((sys.argv[1], int(sys.argv[2])))
while True:
    _, peer = sock.recvfrom(2048)
    sock.sendto(b"pong", peer)
' "$addr" "$port" &
    BG_PIDS+=("$!")
}

start_dns_responder() {
    ip netns exec gwb python3 -c '
import socket
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("10.99.0.2", 53))
while True:
    data, peer = sock.recvfrom(512)
    # Keep the ID and question, set the QR bit, answer NOERROR with no records.
    sock.sendto(data[:2] + b"\x81\x80" + data[4:], peer)
' &
    BG_PIDS+=("$!")
}

start_udp_listener() {
    UDP_LOG=$(mktemp)
    ip netns exec exit python3 -c '
import socket
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("203.0.113.10", 9999))
while True:
    data, peer = sock.recvfrom(2048)
    print("datagram", peer[0], peer[1], len(data), flush=True)
' >"$UDP_LOG" &
    BG_PIDS+=("$!")
}

tcp_connect() {
    # Args: namespace host port timeout-seconds.
    timeout "$4" ip netns exec "$1" python3 -c '
import socket, sys
sock = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=2.0)
sock.close()
' "$2" "$3"
}

dns_query() {
    timeout 4 ip netns exec client python3 -c '
import socket, sys
query = (b"\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00"
         b"\x07example\x03com\x00\x00\x01\x00\x01")
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(2.0)
sock.sendto(query, ("8.8.8.8", 53))
reply, _ = sock.recvfrom(512)
if reply[:2] != query[:2]:
    sys.exit(1)
if not reply[2] & 0x80:
    sys.exit(1)
'
}

udp_quic_reject() {
    timeout 3 ip netns exec client python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(2.0)
sock.connect(("203.0.113.10", 443))
sock.send(b"quic")
try:
    sock.recv(1)
except ConnectionRefusedError:
    sys.exit(0)
except OSError:
    sys.exit(1)
sys.exit(1)
'
}

ipv6_connect() {
    timeout 3 ip netns exec client python3 -c '
import socket, sys, time
start = time.monotonic()
try:
    sock = socket.create_connection(("2001:db8::1", 443), timeout=1.0)
except socket.timeout:
    sys.exit(1)
except OSError:
    sys.exit(0 if time.monotonic() - start < 1.0 else 1)
sys.exit(2)
'
}

udp_quic_getthrough() {
    # With no firewall in the way the UDP listener on 203.0.113.10:443 answers.
    timeout 4 ip netns exec client python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(2.0)
sock.connect(("203.0.113.10", 443))
sock.send(b"quic")
try:
    reply = sock.recv(16)
except OSError:
    sys.exit(1)
sys.exit(0 if reply else 1)
'
}

ipv6_getthrough() {
    # With no firewall in the way the IPv6 listener on 2001:db8::1:443 accepts.
    timeout 4 ip netns exec client python3 -c '
import socket
sock = socket.create_connection(("2001:db8::1", 443), timeout=2.0)
sock.close()
'
}

udp_send() {
    # Arg: destination port on 203.0.113.10.
    timeout 3 ip netns exec client python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.sendto(b"netns-firewall", ("203.0.113.10", int(sys.argv[1])))
' "$1"
}

leak_count() {
    ip netns exec lan nft -j list counter inet leak leaked |
        python3 -c '
import json, sys
for entry in json.load(sys.stdin)["nftables"]:
    if "counter" in entry:
        print(entry["counter"]["packets"])
        break
'
}

marked_tcp_connect() {
    # Args: namespace host port. SO_MARK is what tailscaled sets on its own transport.
    timeout 4 ip netns exec "$1" python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, 0x80000)
sock.settimeout(2.0)
sock.connect((sys.argv[1], int(sys.argv[2])))
sock.close()
' "$2" "$3"
}

marked_udp_reply() {
    # Args: namespace host port. Succeeds when the marked datagram is answered.
    timeout 4 ip netns exec "$1" python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, 0x80000)
sock.settimeout(2.0)
sock.sendto(b"marked-probe", (sys.argv[1], int(sys.argv[2])))
sock.recvfrom(64)
' "$2" "$3"
}

marked_udp_no_reply() {
    # Args: namespace host port. Succeeds when a marked datagram gets no answer.
    timeout 4 ip netns exec "$1" python3 -c '
import socket, sys
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, 0x80000)
sock.settimeout(1.5)
try:
    sock.sendto(b"marked-probe", (sys.argv[1], int(sys.argv[2])))
except PermissionError:
    # EPERM: the output hook dropped the datagram before it left.
    sys.exit(0)
try:
    sock.recvfrom(64)
except socket.timeout:
    sys.exit(0)
sys.exit(1)
' "$2" "$3"
}

doh_update() { # doh conf, allow file
    ip netns exec gwa env \
        GW_NFT_CONF="$A_CONF" \
        GW_STATE_DIR="$TMP_DIR/state" \
        GW_DOH_CONF="$1" \
        GW_DOH_ALLOW="$2" \
        bash "$GW_SETS" update-doh
}

update_ts() { # tailscale fixture command
    # The namespace has no DNS: fail the control-name lookups quickly instead of waiting
    # for the default resolver timeout.
    ip netns exec gwa env \
        RES_OPTIONS="timeout:1 attempts:1" \
        GW_NFT_CONF="$A_CONF" \
        GW_STATE_DIR="$TMP_DIR/state" \
        GW_TAILSCALE="$1" \
        bash "$GW_SETS" update-ts
}

write_doh_conf() { # path, url
    cat > "$1" <<EOF
DOH_MODE=hagezi
DOH_URL=file://$2
DOH_MIN=500
DOH_MAX=20000
EOF
}

write_derp_map() { # path, node count
    local path=$1 count=$2 i
    {
        printf '#!/bin/bash\n'
        printf "cat <<'JSON'\n"
        printf '{"Regions":{"1":{"RegionID":1,"Nodes":[\n'
        for ((i = 1; i <= count; i++)); do
            if [ "$i" -gt 1 ]; then printf ',\n'; fi
            if [ "$i" -eq "$count" ]; then
                # The last node has no IPv4 field: gw-sets must resolve its HostName. A
                # numeric host name keeps the test independent of DNS.
                printf '{"Name":"%s","HostName":"198.51.100.%s"}' "$i" "$((200 + i))"
            else
                # The real derp-map carries an address:port in IPv4, which gw-sets strips.
                printf '{"Name":"%s","IPv4":"198.51.100.%s:443"}' "$i" "$((200 + i))"
            fi
        done
        printf '\n]}}}\n'
        printf 'JSON\n'
    } > "$path"
    chmod +x "$path"
}

uid=$(id -u)
if [ "$uid" -ne 0 ]; then
    echo "run this script as root (sudo)" >&2
    exit 1
fi
require_tools

TMP_DIR=$(mktemp -d)
mkdir -p "$TMP_DIR/state"
write_doh_conf "$TMP_DIR/doh-hagezi.conf" "$DOH_FIXTURES/valid.txt"
write_doh_conf "$TMP_DIR/doh-too-few.conf" "$DOH_FIXTURES/too-few.txt"
write_doh_conf "$TMP_DIR/doh-garbage.conf" "$DOH_FIXTURES/garbage.txt"
printf '198.51.100.150\n' > "$TMP_DIR/allow.txt"
: > "$TMP_DIR/allow-empty.txt"
write_derp_map "$TMP_DIR/derp12.sh" 12
write_derp_map "$TMP_DIR/derp5.sh" 5

started=$(date -Iseconds)
echo "# netns firewall test: $started"
build_topology
configure_addresses
for ns in "${NS_LIST[@]}"; do
    set_forwarding "$ns"
done
load_firewalls
install_lan_counter
start_tcp_listener exit 203.0.113.10 8080
start_tcp_listener lan 203.0.113.10 8080
# Listeners on the ports the blocking cases test, so an unblocked connect succeeds.
start_tcp_listener exit 203.0.113.10 853
start_tcp_listener exit 1.1.1.1 443
start_tcp_listener6 exit 2001:db8::1 443
start_udp_echo exit 203.0.113.10 443
# The DoH set cases: one static resolver, one downloaded entry, and a normal 443 target.
start_tcp_listener exit 185.228.168.9 443
start_tcp_listener exit 198.51.100.100 443
start_tcp_listener exit 198.51.100.150 443
start_tcp_listener exit 203.0.113.10 443
# Marked Tailscale cases: inside and outside ts_v4, on the LAN interface.
start_tcp_listener lan 192.200.0.5 443
start_udp_echo lan 192.200.0.5 3478
start_tcp_listener lan 192.168.1.1 443
start_udp_echo lan 192.168.1.1 3478
start_dns_responder
start_udp_listener
sleep 1

echo
echo "== a: client TCP to 203.0.113.10:8080 through vpn-a and vpn-b"
if tcp_connect client 203.0.113.10 8080 6; then
    pass "a-client-tcp-through-both-gateways"
else
    fail "a-client-tcp-through-both-gateways"
fi

echo
echo "== c: client UDP DNS to 8.8.8.8:53 is DNATed to AdGuard Home on vpn-b"
if dns_query; then
    pass "c-dns-dnat-to-10.99.0.2"
else
    fail "c-dns-dnat-to-10.99.0.2"
fi

echo
echo "== d: client QUIC (UDP 443) is rejected at once"
if udp_quic_reject; then
    pass "d-quic-udp-443-rejected"
else
    fail "d-quic-udp-443-rejected"
fi

echo
echo "== e: client DoT 853 and DoH 1.1.1.1:443 are blocked"
if tcp_connect client 203.0.113.10 853 3; then
    fail "e-dot-853-blocked"
else
    pass "e-dot-853-blocked"
fi
if tcp_connect client 1.1.1.1 443 3; then
    fail "e-doh-1.1.1.1-blocked"
else
    pass "e-doh-1.1.1.1-blocked"
fi

echo
echo "== f: client IPv6 to 2001:db8::1 is reset or unreachable in under 1 s"
if ipv6_connect; then
    pass "f-ipv6-rejected-fast"
else
    fail "f-ipv6-rejected-fast"
fi

echo
echo "== b: without the transit route in vpn-a the flow fails and never reaches the LAN"
ip -n gwa route flush table 100
lan_before=$(leak_count)
lan_connected=0
if tcp_connect client 203.0.113.10 8080 4; then
    lan_connected=1
fi
lan_after=$(leak_count)
if [ "$lan_connected" -eq 0 ] && [ "$lan_before" = "0" ] && [ "$lan_after" = "0" ]; then
    pass "b-missing-transit-route-fails-closed"
else
    fail "b-missing-transit-route-fails-closed"
fi
# Restore the transit route for case g.
ip -n gwa route replace default via 10.99.0.2 dev eth1 table 100

echo
echo "== g: vpn-b forwards transit traffic only to the tunnel"
lines_before=$(wc -l <"$UDP_LOG")
udp_send 9999 >/dev/null 2>&1 || true
sleep 1
lines_after=$(wc -l <"$UDP_LOG")
if [ "$lines_after" -gt "$lines_before" ]; then
    pass "g1-transit-forwarded-to-tailscale0"
else
    fail "g1-transit-forwarded-to-tailscale0"
fi

# Switch gwb's default route to the LAN. The forward chain must drop, not leak.
ip -n gwb route replace default via 192.168.1.1 dev eth0
lan_before=$(leak_count)
lines_before=$(wc -l <"$UDP_LOG")
udp_send 9999 >/dev/null 2>&1 || true
sleep 1
lines_after=$(wc -l <"$UDP_LOG")
lan_after=$(leak_count)
if [ "$lines_after" -eq "$lines_before" ] && [ "$lan_before" = "0" ] && [ "$lan_after" = "0" ]; then
    pass "g2-route-change-does-not-reach-lan"
else
    fail "g2-route-change-does-not-reach-lan"
fi
# Put the tunnel route back for the cases below; the negative control changes it again.
ip -n gwb route replace default via 10.200.0.2 dev tailscale0

echo
echo "== h: the DoH set blocks static resolvers and leaves other 443 destinations alone"
if tcp_connect client 185.228.168.9 443 3; then
    fail "h1-doh-static-185.228.168.9-blocked"
else
    pass "h1-doh-static-185.228.168.9-blocked"
fi
if tcp_connect client 203.0.113.10 443 4; then
    pass "h2-non-doh-443-allowed"
else
    fail "h2-non-doh-443-allowed"
fi

echo
echo "== i: gw-sets update-doh modes, validation and the allow list"
if doh_update "$TMP_DIR/doh-hagezi.conf" "$TMP_DIR/allow-empty.txt"; then
    pass "i1-hagezi-valid-applied"
else
    fail "i1-hagezi-valid-applied"
fi
if tcp_connect client 198.51.100.100 443 3; then
    fail "i1-downloaded-doh-blocked"
else
    pass "i1-downloaded-doh-blocked"
fi
if tcp_connect client 198.51.100.150 443 3; then
    fail "i1-second-downloaded-doh-blocked"
else
    pass "i1-second-downloaded-doh-blocked"
fi

if doh_update "$TMP_DIR/doh-too-few.conf" "$TMP_DIR/allow-empty.txt"; then
    fail "i2-too-few-rejected"
else
    pass "i2-too-few-rejected"
fi
if tcp_connect client 198.51.100.100 443 3; then
    fail "i2-too-few-keeps-previous-set"
else
    pass "i2-too-few-keeps-previous-set"
fi

if doh_update "$TMP_DIR/doh-garbage.conf" "$TMP_DIR/allow-empty.txt"; then
    fail "i3-garbage-rejected"
else
    pass "i3-garbage-rejected"
fi
if tcp_connect client 198.51.100.100 443 3; then
    fail "i3-garbage-keeps-previous-set"
else
    pass "i3-garbage-keeps-previous-set"
fi

if doh_update "$TMP_DIR/doh-hagezi.conf" "$TMP_DIR/allow.txt"; then
    pass "i4-allow-list-applied"
else
    fail "i4-allow-list-applied"
fi
if tcp_connect client 198.51.100.150 443 6; then
    pass "i4-allow-entry-removed"
else
    fail "i4-allow-entry-removed"
fi
if tcp_connect client 198.51.100.100 443 3; then
    fail "i4-other-entries-kept"
else
    pass "i4-other-entries-kept"
fi

if doh_update "$ROOT/gateway/ct-310-vpn-a/etc/gw/doh.conf" "$TMP_DIR/allow-empty.txt"; then
    pass "i5-static-mode-applied"
else
    fail "i5-static-mode-applied"
fi
if tcp_connect client 198.51.100.100 443 6; then
    pass "i5-static-mode-drops-downloaded-entries"
else
    fail "i5-static-mode-drops-downloaded-entries"
fi
if tcp_connect client 185.228.168.9 443 3; then
    fail "i5-static-mode-keeps-static-entries"
else
    pass "i5-static-mode-keeps-static-entries"
fi

echo
echo "== j: marked Tailscale traffic is limited to ts_v4"
if marked_tcp_connect gwa 192.200.0.5 443; then
    pass "j1-marked-tcp-443-inside-ts_v4"
else
    fail "j1-marked-tcp-443-inside-ts_v4"
fi
if marked_udp_reply gwa 192.200.0.5 3478; then
    pass "j2-marked-udp-3478-inside-ts_v4"
else
    fail "j2-marked-udp-3478-inside-ts_v4"
fi
if marked_tcp_connect gwa 192.168.1.1 443; then
    fail "j3-marked-tcp-443-outside-ts_v4-dropped"
else
    pass "j3-marked-tcp-443-outside-ts_v4-dropped"
fi
if marked_udp_no_reply gwa 192.168.1.1 3478; then
    pass "j4-marked-udp-3478-outside-ts_v4-dropped"
else
    fail "j4-marked-udp-3478-outside-ts_v4-dropped"
fi

echo
echo "== k: gw-sets update-ts loads DERP relays and rejects a short map"
if update_ts "$TMP_DIR/derp12.sh"; then
    pass "k1-update-ts-applied"
else
    fail "k1-update-ts-applied"
fi
if ip netns exec gwa nft list set inet gw ts_v4 | grep -q '198\.51\.100\.201'; then
    pass "k2-derp-addresses-added"
else
    fail "k2-derp-addresses-added"
fi
if grep -q '198\.51\.100\.201' "$TMP_DIR/state/ts-v4.txt"; then
    pass "k3-derp-cache-written"
else
    fail "k3-derp-cache-written"
fi
if update_ts "$TMP_DIR/derp5.sh"; then
    fail "k4-short-map-rejected"
else
    pass "k4-short-map-rejected"
fi
if ip netns exec gwa nft list set inet gw ts_v4 | grep -q '198\.51\.100\.201'; then
    pass "k5-short-map-keeps-previous-set"
else
    fail "k5-short-map-keeps-previous-set"
fi

echo
echo "== negative control: gateway filter tables removed, the blocking cases must get through"
ip netns exec gwa nft delete table inet gw 2>/dev/null || true
ip netns exec gwb nft delete table inet gw 2>/dev/null || true
# Restore the routes case g changed, or the traffic cannot reach the exit at all.
ip -n gwa route replace default via 10.99.0.2 dev eth1 table 100
ip -n gwb route replace default via 10.200.0.2 dev tailscale0
sleep 1
nc_bad=""
if ! tcp_connect client 203.0.113.10 853 4; then nc_bad="$nc_bad dot-853"; fi
if ! tcp_connect client 1.1.1.1 443 4; then nc_bad="$nc_bad doh-1.1.1.1"; fi
if ! udp_quic_getthrough; then nc_bad="$nc_bad quic-udp-443"; fi
if ! ipv6_getthrough; then nc_bad="$nc_bad ipv6-2001:db8::1"; fi
if ! tcp_connect client 185.228.168.9 443 4; then
    nc_bad="$nc_bad doh-static-185.228.168.9"
fi
if ! tcp_connect client 198.51.100.100 443 4; then
    nc_bad="$nc_bad doh-hagezi-198.51.100.100"
fi
if ! marked_tcp_connect gwa 192.168.1.1 443; then
    nc_bad="$nc_bad marked-tcp-outside-ts_v4"
fi
if ! marked_udp_reply gwa 192.168.1.1 3478; then
    nc_bad="$nc_bad marked-udp-outside-ts_v4"
fi
if [ -z "$nc_bad" ]; then
    pass "neg-firewall-removed-blocking-cases-get-through"
else
    fail "neg-firewall-removed-blocking-cases-get-through still-blocked:${nc_bad}"
fi

echo
if [ "$FAILED" -ne 0 ]; then
    echo "RESULT: FAIL"
    exit 1
fi
echo "RESULT: PASS"
