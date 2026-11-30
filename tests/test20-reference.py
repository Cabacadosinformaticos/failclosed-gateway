"""Test 20 reference: the 126 ad and tracker hosts asked to an unfiltered resolver (1.1.1.1).

Run while the client does not use the gateway (through the gateway, port 53 is redirected to
AdGuard Home whatever server is asked). Prints how many hosts get a real address.
"""
import os, socket, struct, sys

hosts = [l.split()[1] for l in open(sys.argv[1], encoding="utf-8") if l.startswith("BLOCKED")]
answered = 0
for h in hosts:
    q = os.urandom(2) + bytes([1, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    q += b"".join(bytes([len(p)]) + p.encode() for p in h.split(".")) + bytes([0, 0, 1, 0, 1])
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.settimeout(3)
    try:
        u.sendto(q, ("1.1.1.1", 53))
        r = u.recv(1500)
        answered += struct.unpack(">H", r[6:8])[0] > 0 and b"\x00\x00\x00\x00" not in r[-4:]
    except OSError:
        pass
print(f'{{"setup": "reference: unfiltered resolver 1.1.1.1", "ad_hosts_resolved": "{answered}/{len(hosts)}"}}')
