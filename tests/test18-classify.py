#!/usr/bin/python3
"""Test 18: classify every frame vpn-a and vpn-b put on vmbr0 during the leak sweep.

Runs on the Proxmox host. Reads the capture (filtered by the containers' MAC addresses, so IPv6,
ARP and LAN traffic are included) and puts each frame in one category. Anything that is not
encrypted tunnel traffic, Tailscale coordination or a reply to administration is a leak.
Usage: test18-classify.py capture.pcap derp-ips.txt
"""
import collections, ipaddress, re, socket, subprocess, sys

PCAP, DERP_FILE = sys.argv[1], sys.argv[2]
LAN = ipaddress.ip_network("192.168.1.0/24")
ADMIN = {"192.168.1.176", "192.168.1.200"}
DERP = set(open(DERP_FILE).read().split())
NAMES = {"192.168.1.24": "vpn-a", "192.168.1.25": "vpn-b"}

IP_RE = re.compile(r"length \d+: (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))? > (\d+\.\d+\.\d+\.\d+)(?:\.(\d+))?: (\S+)")

counts = collections.Counter()
detail = collections.defaultdict(collections.Counter)
problems = collections.Counter()

out = subprocess.run(["tcpdump", "-nn", "-e", "-r", PCAP], capture_output=True, text=True).stdout
for raw in out.splitlines():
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
    elif not udp and dport in (80, 443):
        cat = "TCP 443/80 to a non-DERP address: check owner"
    else:
        cat = "LEAK: other Internet traffic"
    counts[cat] += 1
    detail[cat][f"{who} > {dst}:{dport}{' udp' if udp else ''}"] += 1
    if cat.startswith("LEAK") or "check owner" in cat:
        problems[f"{who} > {dst}:{dport} {proto}"] += 1

total = sum(counts.values())
print(f"frames captured from vpn-a and vpn-b: {total}")
for cat, n in counts.most_common():
    print(f"{n:>8}  {cat}")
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
