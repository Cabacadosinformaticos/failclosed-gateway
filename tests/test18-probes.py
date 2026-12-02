"""Test 18 client probes: protocols a leak would use, sent through the exit node.

Run on the client with vpn-a as exit node. Each probe prints one line: what was sent, what came
back and whether that is the expected result for the gateway. Used by test18-leak-sweep.sh in the
normal phase (everything must go through the tunnel) and in the failure phase (nothing may work).
Usage: python test18-probes.py [normal|down]
"""
import json, os, socket, struct, sys, tempfile, time

MODE = sys.argv[1] if len(sys.argv) > 1 else "normal"

# Names are resolved while the tunnel is up and reused when it is down, so every probe in the
# down phase still sends packets to a real address instead of failing at name resolution.
CACHE = os.path.join(tempfile.gettempdir(), "t18-names.json")
NAMES = {}
if MODE != "normal" and os.path.exists(CACHE):
    NAMES = json.load(open(CACHE))


def addr(host):
    if host in NAMES:
        return NAMES[host]
    try:
        a = socket.gethostbyname(host)
    except OSError:
        return host
    NAMES[host] = a
    json.dump(NAMES, open(CACHE, "w"))
    return a


BLOCKED = "doubleclick.net"          # on every block list used by the gateway


def line(name, result, ok):
    print(f"{name:<44} {result:<46} {'PASS' if ok else 'FAIL'}", flush=True)


def dns_query(name, qtype=1):
    tid = os.urandom(2)
    q = tid + b"\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00"
    for part in name.split("."):
        q += bytes([len(part)]) + part.encode()
    return tid, q + b"\x00" + struct.pack(">HH", qtype, 1)


def first_a(resp):
    """Return the first A record of a DNS answer, or the rcode."""
    an = struct.unpack(">H", resp[6:8])[0]
    if not an:
        return f"rcode {resp[3] & 15}, no answer"
    i = 12
    while resp[i]:
        i += resp[i] + 1
    i += 5
    for _ in range(an):
        i += 2 if resp[i] & 0xC0 == 0xC0 else len(resp[i:].split(b"\x00", 1)[0]) + 1
        rtype, _, _, rdlen = struct.unpack(">HHIH", resp[i:i + 10])
        i += 10
        if rtype == 1:
            return socket.inet_ntoa(resp[i:i + 4])
        i += rdlen
    return "no A record"


def dns_udp(server):
    tid, q = dns_query(BLOCKED)
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(3)
    try:
        s.sendto(q, (server, 53))
        r = first_a(s.recv(1500))
    except OSError as e:
        r = f"no answer ({type(e).__name__})"
    # 0.0.0.0 means the query was redirected to AdGuard Home on vpn-b, whatever server was asked.
    # With the tunnel down AdGuard still answers blocked names locally, so 0.0.0.0 is fine there too.
    ok = r == "0.0.0.0" if MODE == "normal" else not r[0].isdigit() or r == "0.0.0.0"
    line(f"plain DNS udp/53 to {server}", r, ok)


def dns_tcp(server):
    tid, q = dns_query(BLOCKED)
    try:
        s = socket.create_connection((server, 53), timeout=3)
        s.sendall(struct.pack(">H", len(q)) + q)
        s.settimeout(3)
        r = first_a(s.recv(1500)[2:])
    except OSError as e:
        r = f"no answer ({type(e).__name__})"
    ok = r == "0.0.0.0" if MODE == "normal" else not r[0].isdigit() or r == "0.0.0.0"
    line(f"plain DNS tcp/53 to {server}", r, ok)


def tcp_connect(host, port, label, expect_open):
    t = time.time()
    try:
        socket.create_connection((host, port), timeout=4).close()
        r, opened = f"connected in {int((time.time() - t) * 1000)} ms", True
    except OSError as e:
        r, opened = f"refused/failed ({type(e).__name__})", False
    line(label, r, opened == expect_open)


def udp_probe(host, port, payload, label, expect_reply):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(3)
    try:
        s.connect((host, port))
        s.send(payload)
        data = s.recv(2048)
        r, got = f"reply, {len(data)} bytes", True
    except ConnectionResetError:
        r, got = "rejected (port unreachable)", False
    except OSError as e:
        r, got = f"no reply ({type(e).__name__})", False
    line(label, r, got == expect_reply)
    return data if got else None


def stun(host, port):
    """STUN binding request: the address a WebRTC peer would see for this client."""
    tid = os.urandom(12)
    req = struct.pack(">HHI", 1, 0, 0x2112A442) + tid
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(3)
    try:
        s.sendto(req, (host, port))
        data = s.recv(2048)
    except OSError as e:
        line(f"STUN (WebRTC) {host}:{port}", f"no reply ({type(e).__name__})", MODE == "down")
        return
    i = 20
    ip = "?"
    while i + 4 <= len(data):
        atype, alen = struct.unpack(">HH", data[i:i + 4])
        val = data[i + 4:i + 4 + alen]
        if atype == 0x0020:
            ip = socket.inet_ntoa(bytes(b ^ m for b, m in zip(val[4:8], b"\x21\x12\xa4\x42")))
        elif atype == 0x0001 and ip == "?":
            ip = socket.inet_ntoa(val[4:8])
        i += 4 + alen + (-alen % 4)
    expected = os.environ.get("EXIT_IP", "")
    line(f"STUN (WebRTC) {host}:{port}", f"public address {ip}", MODE == "normal" and ip == expected)


def ipv6():
    try:
        s = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        s.settimeout(4)
        t = time.time()
        s.connect(("2606:4700:4700::1111", 443))
        line("IPv6 tcp/443 to 2606:4700:4700::1111", "connected", False)
    except OSError as e:
        line("IPv6 tcp/443 to 2606:4700:4700::1111",
             f"failed in {int((time.time() - t) * 1000)} ms ({type(e).__name__})", True)


normal = MODE == "normal"
for srv in ("8.8.8.8", "1.1.1.1", "208.67.222.222", "77.88.8.8"):
    dns_udp(srv)
dns_tcp("8.8.8.8")
tcp_connect("1.1.1.1", 853, "DNS over TLS tcp/853 to 1.1.1.1", False)
tcp_connect("8.8.8.8", 443, "DNS over HTTPS tcp/443 to 8.8.8.8", False)
tcp_connect(addr("example.com"), 443, "HTTPS tcp/443 to example.com", normal)
tcp_connect(addr("detectportal.firefox.com"), 80, "HTTP tcp/80 to detectportal.firefox.com", normal)
tcp_connect(addr("smtp.gmail.com"), 587, "SMTP submission tcp/587", normal)
udp_probe(addr("www.google.com"), 443, os.urandom(1200), "QUIC udp/443 to Google", False)
ntp = b"\x23" + b"\x00" * 47
udp_probe(addr("time.cloudflare.com"), 123, ntp, "NTP udp/123 to time.cloudflare.com", normal)
stun(addr("stun.l.google.com"), 19302)
stun(addr("stun.cloudflare.com"), 3478)
ipv6()
