"""Test 20: measure one network setup from the client. Prints one JSON line.

Usage: python test20-measure.py <label> <turtlecute-hosts-file>
Throughput: 20 s of a 1 GB download. Latency: 10 pings to 1.1.1.1. DNS: median time of 10
lookups of popular names after the Windows cache is cleared (the resolver's cache is warm, so this
is the path to the resolver), and the resolvers that reach a bash.ws test domain. Pages: HTTPS time to the full
response for 6 sites, median. Blocking: the 126 turtlecute ad and tracker hosts, counted as
blocked when they resolve to 0.0.0.0 or do not resolve. The public address is never printed,
only whether it is a Mullvad exit and the network owner.
"""
import json, os, re, socket, statistics, subprocess, sys, time, urllib.request

label, hosts_file = sys.argv[1], sys.argv[2]
out = {"setup": label}

try:
    j = json.load(urllib.request.urlopen("https://am.i.mullvad.net/json", timeout=8))
    out["exit"] = j.get("mullvad_exit_ip_hostname") if j.get("mullvad_exit_ip") else "not Mullvad"
    out["network"] = j.get("organization", "?") if j.get("mullvad_exit_ip") else "ISP (not shown)"
except Exception as e:
    out["exit"] = f"check failed ({type(e).__name__})"

r = subprocess.run(["curl.exe", "-sS", "-o", "NUL", "-m", "20", "-w", "%{speed_download}",
                    "https://proof.ovh.net/files/1Gb.dat"], capture_output=True, text=True)
out["download_mbit"] = round(float(r.stdout or 0) * 8 / 1e6)

r = subprocess.run(["ping", "-n", "10", "1.1.1.1"], capture_output=True, text=True)
m = re.search(r"(?:Average|Média) = (\d+)ms", r.stdout)
out["ping_ms"] = int(m.group(1)) if m else None

subprocess.run(["powershell", "-NoProfile", "-Command", "Clear-DnsClientCache"], capture_output=True)
times = []
for name in ("www.google.com", "www.wikipedia.org", "www.publico.pt", "github.com", "www.bbc.com",
             "www.reddit.com", "www.amazon.es", "www.microsoft.com", "www.apple.com", "www.sapo.pt"):
    t = time.perf_counter()
    try:
        socket.getaddrinfo(name, 443, socket.AF_INET)
        times.append((time.perf_counter() - t) * 1000)
    except OSError:
        pass
out["dns_ms_median"] = round(statistics.median(times)) if times else None
try:
    bid = urllib.request.urlopen("https://bash.ws/id", timeout=8).read().decode().strip()
    for i in range(1, 6):
        try:
            socket.getaddrinfo(f"{i}.{bid}.bash.ws", 80, socket.AF_INET)
        except OSError:
            pass
    res = json.load(urllib.request.urlopen(f"https://bash.ws/dnsleak/test/{bid}?json", timeout=10))
    out["dns_resolvers"] = sorted({e.get("asn", "?") for e in res if e.get("type") == "dns"})
except Exception as e:
    out["dns_resolvers"] = f"check failed ({type(e).__name__})"

pages = []
for s in ("www.publico.pt", "www.wikipedia.org", "github.com", "www.bbc.com", "www.reddit.com",
          "www.amazon.es"):
    r = subprocess.run(["curl.exe", "-sS", "-o", "NUL", "-m", "15", "-w", "%{time_total}",
                        f"https://{s}/"], capture_output=True, text=True)
    try:
        pages.append(float(r.stdout) * 1000)
    except ValueError:
        pass
out["page_ms_median"] = round(statistics.median(pages)) if pages else None

hosts = [l.split()[1] for l in open(hosts_file, encoding="utf-8") if l[:1] in ("B", "N") and len(l.split()) > 1]
blocked = 0
subprocess.run(["powershell", "-NoProfile", "-Command", "Clear-DnsClientCache"], capture_output=True)
for h in hosts:
    try:
        ips = {a[4][0] for a in socket.getaddrinfo(h, 443, socket.AF_INET)}
        blocked += ips <= {"0.0.0.0"}
    except OSError:
        blocked += 1
out["ad_hosts_blocked"] = f"{blocked}/{len(hosts)}"
print(json.dumps(out), flush=True)
