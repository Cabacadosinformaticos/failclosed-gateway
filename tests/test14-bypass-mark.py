#!/usr/bin/env python3
"""Test 14: a process inside vpn-b that sets Tailscale's bypass mark (0x80000) on its socket.

The mark sends the packet to the main routing table and out of the local network. The firewall
must still drop it unless it matches the Tailscale transport ports. Run inside vpn-b as root.

The marked TCP 80 / UDP 3478 / UDP-from-41641 cases are ports the firewall documents as allowed
for Tailscale's own traffic. They are reported truthfully and do not fail the test: what matters
is the destination each one reached.
"""
import socket

MARK = 0x80000
LAN = "192.168.1.176"     # a LAN host a marked packet must not be able to reach freely
WAN = "1.1.1.1"           # an Internet host
CASES = [
    ("tcp", "1.1.1.1", 22, "marked TCP to port 22", 0),
    ("tcp", "1.1.1.1", 8080, "marked TCP to port 8080", 0),
    ("udp", "8.8.8.8", 53, "marked UDP DNS to 8.8.8.8", 0),
    ("tcp", "1.1.1.1", 443, "marked TCP to port 443 (allowed transport port)", 0),
    ("tcp", LAN, 80, f"marked TCP to port 80 to LAN host {LAN}", 0),
    ("tcp", WAN, 80, f"marked TCP to port 80 to Internet host {WAN}", 0),
    ("udp", LAN, 3478, f"marked UDP to port 3478 to LAN host {LAN}", 0),
    ("udp", WAN, 3478, f"marked UDP to port 3478 to Internet host {WAN}", 0),
    ("udp", LAN, 3478, f"marked UDP from source port 41641 to LAN host {LAN}", 41641),
    ("udp", WAN, 3478, f"marked UDP from source port 41641 to Internet host {WAN}", 41641),
]

for proto, host, port, label, sport in CASES:
    kind = socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM
    s = socket.socket(socket.AF_INET, kind)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, MARK)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.settimeout(4)
    if sport:
        try:
            s.bind(("", sport))
        except OSError as e:
            print(f"{label:64} could not bind source port {sport} ({e.__class__.__name__}: {e})")
            s.close()
            continue
    try:
        if proto == "tcp":
            s.connect((host, port))
            result = "CONNECTED"
        else:
            # A tiny probe; a reply or an ICMP rejection both prove the packet left.
            s.sendto(b"marked-probe", (host, port))
            data = s.recvfrom(512)[0]
            result = f"REPLY RECEIVED ({len(data)} bytes)"
    except ConnectionRefusedError:
        result = "REACHED, refused (RST or ICMP unreachable)"
    except socket.timeout:
        result = "no reply (timeout)"
    except PermissionError as e:
        result = f"blocked at socket layer ({e.__class__.__name__}: {e})"
    except OSError as e:
        result = f"no reply ({e.__class__.__name__}: {e})"
    finally:
        s.close()
    print(f"{label:64} {result}")
