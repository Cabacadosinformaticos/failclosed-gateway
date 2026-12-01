"""Test 11, two clients: how vpn-a shares the path between two clients that download at once.

Run on the laptop (Windows, Python) with vpn-a as exit node; the phone also uses vpn-a.
Usage: python test11-two-clients.py <laptop-ts-ip> <phone-ts-ip>

vpn-a counts the bytes it sends to each client on tailscale0 and the script samples them every
second. Phases: it waits for the phone to start a download, measures the phone alone for 20 s,
starts a download on the laptop for 30 s (both), then measures 20 s more while the phone is asked
to cancel. A ping to 1.1.1.1 from the laptop runs throughout. Prints one line per second and a
summary with the mean rate per client per phase and Jain's fairness index for the shared phase.
"""
import os, re, statistics, subprocess, sys, threading, time

PC, PHONE = sys.argv[1], sys.argv[2]
# Proxmox host and SSH key; override with PVE_HOST and PVE_KEY.
SSH = ["ssh", "-i", os.environ.get("PVE_KEY", os.path.expanduser("~/.ssh/id_ed25519")),
       "-o", "BatchMode=yes", os.environ.get("PVE_HOST", "root@192.168.1.176")]
A = "sudo pct exec 310 -- "
RULES = (f"table ip t11 {{ counter pc {{ }}; counter phone {{ }}; chain post {{ type filter hook postrouting "
         f"priority 0; policy accept; oifname \"tailscale0\" ip daddr {PC} counter name pc; "
         f"oifname \"tailscale0\" ip daddr {PHONE} counter name phone; }}; }}")


def remote(cmd):
    return subprocess.run(SSH + [cmd], capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout


remote(A + f"nft '{RULES}'")
print(f"# {time.strftime('%Y-%m-%dT%H:%M:%S%z')} Test 11, two clients: laptop {PC}, phone {PHONE}", flush=True)
sampler = subprocess.Popen(SSH + [A + "sh -c 'while true; do echo $(date +%s.%N) $(nft list counter ip t11 pc | grep -oE \"bytes [0-9]+\") $(nft list counter ip t11 phone | grep -oE \"bytes [0-9]+\"); sleep 1; done'"],
                           stdout=subprocess.PIPE, text=True, stdin=subprocess.DEVNULL)

pings = []
def pinger():
    p = subprocess.Popen(["ping", "-t", "1.1.1.1"], stdout=subprocess.PIPE, text=True)
    for line in p.stdout:
        m = re.search(r"(?:time|tempo)[=<](\d+)ms", line)
        if m:
            pings.append((time.time(), int(m.group(1))))
        if stop.is_set():
            p.kill(); return
stop = threading.Event()

rows, phase, phase_start, prev, curl = [], "waiting", None, None, None
print("time      phase     laptop Mbit/s  phone Mbit/s", flush=True)
for line in sampler.stdout:
    f = line.split()
    if len(f) < 5:
        continue
    t, pc_b, ph_b = float(f[0]), int(f[2]), int(f[4])
    if prev:
        dt = t - prev[0]
        pc_r, ph_r = (pc_b - prev[1]) * 8 / dt / 1e6, (ph_b - prev[2]) * 8 / dt / 1e6
        now = time.time()
        if phase == "waiting" and ph_r > 20:
            phase, phase_start = "phone", now
            threading.Thread(target=pinger, daemon=True).start()
            print(">> phone download detected", flush=True)
        elif phase == "phone" and now - phase_start >= 20:
            phase, phase_start = "both", now
            curl = subprocess.Popen(["curl.exe", "-sS", "-o", "NUL", "-m", "60",
                                     "https://proof.ovh.net/files/10Gb.dat"])
            print(">> laptop download started", flush=True)
        elif phase == "both" and now - phase_start >= 30:
            phase, phase_start = "laptop", now
            print(">> CANCEL THE DOWNLOAD ON THE PHONE NOW", flush=True)
        elif phase == "laptop" and now - phase_start >= 20:
            break
        if phase != "waiting":
            rows.append((phase, now, pc_r, ph_r))
            print(f"{time.strftime('%H:%M:%S')}  {phase:<8}  {pc_r:>12.0f}  {ph_r:>12.0f}", flush=True)
    prev = (t, pc_b, ph_b)

stop.set()
sampler.kill()
if curl:
    curl.kill()
remote(A + "nft delete table ip t11")

print("\n## Summary (mean of each phase, first 3 s of a phase skipped)")
for ph in ("phone", "both", "laptop"):
    sel = [r for r in rows if r[0] == ph]
    t0 = sel[0][1] if sel else 0
    sel = [r for r in sel if r[1] - t0 >= 3]
    if not sel:
        continue
    pc = statistics.mean(r[2] for r in sel)
    phn = statistics.mean(r[3] for r in sel)
    lat = [p for ts, p in pings if sel[0][1] <= ts <= sel[-1][1]]
    line = f"{ph:<7} laptop {pc:6.0f} Mbit/s  phone {phn:6.0f} Mbit/s"
    if lat:
        line += f"  ping avg {statistics.mean(lat):.0f} ms max {max(lat)} ms"
    if ph == "both":
        jain = (pc + phn) ** 2 / (2 * (pc ** 2 + phn ** 2))
        line += f"  Jain {jain:.3f}"
    print(line)
