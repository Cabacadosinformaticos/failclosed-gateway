#!/bin/bash
# Test 15: MSS on vpn-a's tunnel and throughput while the gateway is loaded.
# Run from the laptop (Git Bash on Windows) with vpn-a as exit node.
# Captures the SYN packets on vpn-a's tailscale0 while this laptop opens HTTPS connections,
# then runs three 20 s downloads and samples each container's CPU and memory from its cgroup.

set -euo pipefail

HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
URL=https://proof.ovh.net/files/10Gb.dat
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }

echo "# $(date -Iseconds) Test 15, MSS on vpn-a and throughput from this laptop"
echo "host nproc: $(r 'nproc')"
for c in 310 311; do
  echo "ct $c configured: $(r "sudo pct config $c" | grep -E '^(cores|memory):' | tr '\n' ' ')"
done

echo
echo "## SYN packets on vpn-a tailscale0 (MSS after clamping)"
SYN_LOG=$(mktemp)
r "sudo pct exec 310 -- timeout 25 tcpdump -ni tailscale0 -c 20 'tcp[tcpflags] & tcp-syn != 0'" >"$SYN_LOG" 2>&1 &
SYN_PID=$!
sleep 2
for u in https://example.com https://www.wikipedia.org https://github.com https://proof.ovh.net https://www.cloudflare.com https://www.google.com; do
  curl.exe -sS -m5 -o NUL "$u" >/dev/null 2>&1 || true
done
wait "$SYN_PID" 2>/dev/null || true
cat "$SYN_LOG"
echo "MSS values seen:"
grep -oE 'mss [0-9]+' "$SYN_LOG" | awk '{print $2}' | sort -n | uniq -c || true
rm -f "$SYN_LOG"

echo
echo "## Three 20 s downloads, with cgroup samples from both containers"
RATES=$(mktemp)
for i in 1 2 3; do
  SAMPLE=$(mktemp)
  # One sample per second on the host: timestamp, usage_usec and memory.current of each cgroup.
  r 'for i in $(seq 1 22); do t=$(date +%s.%N); a=$(grep -m1 usage_usec /sys/fs/cgroup/lxc/310/cpu.stat | cut -d" " -f2); b=$(grep -m1 usage_usec /sys/fs/cgroup/lxc/311/cpu.stat | cut -d" " -f2); am=$(cat /sys/fs/cgroup/lxc/310/memory.current); bm=$(cat /sys/fs/cgroup/lxc/311/memory.current); echo "$t $a $b $am $bm"; sleep 1; done' >"$SAMPLE" 2>/dev/null &
  SMP_PID=$!
  sleep 1
  if DL=$(curl.exe -sS -m 20 -o NUL -w '%{size_download} %{time_total}' "$URL" 2>/dev/null); then
    DL_RC=0
  else
    DL_RC=$?
  fi
  wait "$SMP_PID" 2>/dev/null || true
  SIZE=$(printf '%s\n' "$DL" | awk '{print $1}')
  TIME=$(printf '%s\n' "$DL" | awk '{print $2}')
  RATE=$(awk -v s="${SIZE:-0}" -v t="${TIME:-0}" 'BEGIN { if (t > 0) printf "%.1f", s * 8 / t / 1e6; else printf "0.0" }')
  STATS=$(awk '
    NR == 1 { t0 = $1; a0 = $2; b0 = $3; t = $1; a = $2; b = $3; n = 1; sa = $4; sb = $5; pa = 0; pb = 0; next }
    {
      dt = $1 - t
      if (dt > 0) {
        ca = ($2 - a) / dt / 1e6 * 100
        cb = ($3 - b) / dt / 1e6 * 100
        if (ca > pa) pa = ca
        if (cb > pb) pb = cb
      }
      t = $1; a = $2; b = $3; n++
      sa += $4; sb += $5
    }
    END {
      if (n < 2) { print "0 0 0 0 0 0"; exit }
      dur = t - t0
      ca = (dur > 0) ? (a - a0) / dur / 1e6 * 100 : 0
      cb = (dur > 0) ? (b - b0) / dur / 1e6 * 100 : 0
      printf "%.1f %.1f %.1f %.1f %.1f %.1f\n", ca, pa, cb, pb, sa / n / 1048576, sb / n / 1048576
    }' "$SAMPLE")
  read -r CPUA PEAKA CPUB PEAKB MEMA MEMB <<<"$STATS"
  printf 'download %d: %s Mbit/s (curl exit %d), CPU vpn-a avg %s%% peak %s%%, vpn-b avg %s%% peak %s%%; memory vpn-a %s MB, vpn-b %s MB\n' \
    "$i" "$RATE" "$DL_RC" "$CPUA" "$PEAKA" "$CPUB" "$PEAKB" "$MEMA" "$MEMB"
  echo "$RATE" >>"$RATES"
  rm -f "$SAMPLE"
  sleep 1
done
echo "median download rate over the three runs: $(sort -n "$RATES" | awk '{a[NR]=$1} END { if (NR == 0) print "0.0"; else if (NR % 2) printf "%.1f", a[(NR + 1) / 2]; else printf "%.1f", (a[NR / 2] + a[NR / 2 + 1]) / 2 }') Mbit/s"
rm -f "$RATES"
