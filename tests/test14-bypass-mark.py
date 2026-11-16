#!/usr/bin/env python3
"""Test 14: a process inside vpn-b that sets Tailscale's bypass mark (0x80000) on its socket.

The mark sends the packet to the main routing table and out of the local network. The firewall
must still drop it unless it matches the Tailscale transport ports. Run inside vpn-b as root.
"""
import socket

MARK = 0x80000
CASES = [
    ("tcp", "1.1.1.1", 22, "marked TCP to port 22"),
    ("tcp", "1.1.1.1", 8080, "marked TCP to port 8080"),
    ("udp", "8.8.8.8", 53, "marked UDP DNS to 8.8.8.8"),
    ("tcp", "1.1.1.1", 443, "marked TCP to port 443 (allowed transport port)"),
]

for proto, host, port, label in CASES:
    kind = socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM
    s = socket.socket(socket.AF_INET, kind)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_MARK, MARK)
    s.settimeout(4)
    try:
        if proto == "tcp":
            s.connect((host, port))
            result = "CONNECTED"
        else:
            # A DNS query for example.com; a reply means the packet left.
            q = bytes.fromhex("abcd01000001000000000000076578616d706c6503636f6d0000010001")
            s.sendto(q, (host, port))
            s.recvfrom(512)
            result = "REPLY RECEIVED"
    except (socket.timeout, OSError) as e:
        result = f"blocked ({e.__class__.__name__}: {e})"
    finally:
        s.close()
    print(f"{label:48} {result}")
