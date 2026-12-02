#!/usr/bin/python3
"""Test 18: classify every frame vpn-a and vpn-b put on vmbr0 during the leak sweep.

Runs on the Proxmox host. Reads the capture (filtered by the containers' MAC addresses, so IPv6,
ARP and LAN traffic are included) and puts each frame in one category. Anything that is not
encrypted tunnel traffic, Tailscale coordination, a Tailscale control/log server or a reply to
administration is a leak.

Usage: test18-classify.py capture.pcap derp-ips.txt [control-ips.txt]

The optional third file holds the IPv4 addresses of the Tailscale control and log servers,
resolved by test18-leak-sweep.sh on the host at run time. TCP 443/80 to one of them is
coordination traffic, not client data. TCP 443/80 to an address in neither list is a leak.
"""
import collections, ipaddress, os, re, socket, subprocess, sys

if len(sys.argv) < 3:
    sys.stderr.write("usage: test18-classify.py capture.pcap derp-ips.txt [control-ips.txt]\n")
    sys.exit(2)

PCAP, DERP_FILE = sys.argv[1], sys.argv[2]
CONTROL_FILE = sys.argv[3] if len(sys.argv) > 3 else None
LAN = ipaddress.ip_network("192.168.1.0/24")
ADMIN = {"192.168.1.176", "192.168.1.200"}
NAMES = {"192.168.1.24": "vpn-a", "192.168.1.25": "vpn-b"}

IP_RE = re.compile(r"length \d+: (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))? > (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))?: (\S+)")


def load_ips(path):
    if not path:
        return set()
    try:
        with open(path) as f:
            return set(f.read().split())
    except OSError:
        return set()


DERP = load_ips(DERP_FILE)
CONTROL = load_ips(CONTROL_FILE)
# Tailscale's control plane and log servers answer from two ARIN blocks registered to Tailscale
# Inc. (TAILS): 192.200.0.0/24 and 199.165.136.0/24. DNS returns a different address of each block
# from run to run, so the blocks are trusted as a whole, in addition to the resolved addresses.
TAILSCALE_NETS = (ipaddress.ip_network("192.200.0.0/24"), ipaddress.ip_network("199.165.136.0/24"))


def is_tailscale_control(ip):
    if ip in CONTROL:
        return True
    try:
        return any(ipaddress.ip_address(ip) in n for n in TAILSCALE_NETS)
    except ValueError:
        return False

# A missing or unreadable capture must never be reported as a clean run.
if not os.path.isfile(PCAP) or not os.access(PCAP, os.R_OK):
    print(f"RESULT: FAIL, capture missing or unreadable: {PCAP}")
    sys.exit(1)

run = subprocess.run(["tcpdump", "-nn", "-e", "-r", PCAP], capture_output=True, text=True)
if run.returncode != 0 and not run.stdout.strip():
    print(f"RESULT: FAIL, cannot read capture {PCAP}: {run.stderr.strip()}")
    sys.exit(1)

# TLS server names: Tailscale moves DERP relays between addresses, and a node at boot may still use
# an address that is no longer in the published DERP map. A TLS ClientHello whose server name is a
# tailscale.com host identifies such a connection; captures need a snap length of at least 400.
SNI_TS = {}
_cur = None
for _line in subprocess.run(["tcpdump", "-nn", "-A", "-r", PCAP, "tcp dst port 443"],
                            capture_output=True, text=True, errors="replace").stdout.splitlines():
    _m = re.search(r" > (\d+\.\d+\.\d+\.\d+)\.443: ", _line)
    if _m:
        _cur = _m.group(1)
        continue
    _n = re.search(r"([a-z0-9-]+(?:\.[a-z0-9-]+)*\.tailscale\.com)", _line)
    if _cur and _n:
        SNI_TS[_cur] = _n.group(1)

counts = collections.Counter()
detail = collections.defaultdict(collections.Counter)
problems = collections.Counter()

for raw in run.stdout.splitlines():
    if "ethertype ARP" in raw:
        counts["ARP on the LAN"] += 1
        continue
    if "ethertype IPv6" in raw:
        # Only link-local neighbour discovery would be acceptable; nothing else may appear.
        cat = "IPv6 link-local ND" if " fe80::" in raw and "ICMP6" in raw else "LEAK: IPv6"
        counts[cat] += 1
        if cat.startswith("LEAK"):
            problems[raw.split(": ", 1)[-1][:120]] += 1
        continue
    m = IP_RE.search(raw)
    if not m:
        counts["LEAK: unparsed frame"] += 1
        problems[raw[:140]] += 1
        continue
    src, sport, dst, dport, proto = m.groups()
    who = NAMES.get(src, src)
    sport, dport = int(sport or 0), int(dport or 0)
    udp = "UDP" in raw.split(dst, 1)[1][:40]
    icmp = proto.startswith("ICMP")
    if ipaddress.ip_address(dst) in LAN:
        if dst in ADMIN and sport in (22, 3000) and not udp:
            cat = "reply to administration (SSH, AdGuard UI)"
        elif udp and sport == 41641:
            cat = "Tailscale WireGuard to a LAN peer (encrypted)"
        elif icmp:
            cat = "ICMP on the LAN"
        else:
            cat = "LEAK: other LAN traffic"
    elif udp and dport == 51820 and who == "vpn-b":
        cat = "WireGuard to the Mullvad server (encrypted)"
    elif udp and sport == 41641:
        cat = "Tailscale WireGuard/disco to a peer address (encrypted)"
    elif udp and dport == 3478 and dst in DERP:
        cat = "STUN to a Tailscale DERP server (no client data)"
    elif not udp and dport in (80, 443) and dst in DERP:
        cat = "TLS to a Tailscale DERP relay (no client data)"
    elif not udp and dport in (80, 443) and is_tailscale_control(dst):
        cat = "Tailscale control or log server (no client data)"
    elif not udp and dport == 443 and dst in SNI_TS and who in ("vpn-a", "vpn-b"):
        cat = "TLS to a Tailscale server named in the handshake (no client data)"
    elif not udp and dport in (80, 443):
        cat = "LEAK: TCP 443/80 to a non-Tailscale address"
    else:
        cat = "LEAK: other Internet traffic"
    counts[cat] += 1
    detail[cat][f"{who} > {dst}:{dport}{' udp' if udp else ''}"] += 1
    if cat.startswith("LEAK"):
        problems[f"{who} > {dst}:{dport} {proto}"] += 1

total = sum(counts.values())
print(f"frames captured from vpn-a and vpn-b: {total}")
for cat, n in counts.most_common():
    print(f"{n:>8}  {cat}")
if total == 0:
    print("\nRESULT: FAIL, capture has 0 frames")
    sys.exit(1)
print()
print("destinations per category (top 5):")
for cat in detail:
    print(f"  {cat}")
    for k, n in detail[cat].most_common(5):
        print(f"    {n:>7}  {k}")
print()
if problems:
    print("frames to review:")
    for k, n in problems.most_common(30):
        ip = k.split(" > ")[-1].split(":")[0] if " > " in k else ""
        try:
            name = socket.gethostbyaddr(ip)[0] if ip else ""
        except OSError:
            name = "no PTR"
        print(f"  {n:>6}  {k}  {name}")
leaks = sum(n for c, n in counts.items() if c.startswith("LEAK"))
print(f"\nRESULT: {'PASS' if leaks == 0 else 'FAIL'}, {leaks} leaked frames")
sys.exit(0 if leaks == 0 else 1)
