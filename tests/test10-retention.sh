#!/bin/bash
# Test 10: no client DNS activity is written to vpn-b's disk.
# Run on the Proxmox host as root. Queries unique canary names through AdGuard Home,
# restarts the service, reboots the container, then searches the files and the raw volume.

A=310
B=311
LV=/dev/pve/vm-311-disk-0
TAG="si-canary-$(date +%s)"
NAMES="$TAG-a.example.com $TAG-b.example.org $TAG-c.example.net"

echo "# $(date -Iseconds) Test 10, retention on vpn-b"
echo "canary tag: $TAG"

pct exec $A -- bash -c "for n in $NAMES; do dig +short +time=3 @10.99.0.2 \$n >/dev/null; done; echo queried: $NAMES"

search() {
  echo "-- $1"
  echo -n "files under / (excluding /proc /sys /dev /run): "
  pct exec $B -- bash -c "grep -rIl --exclude-dir={proc,sys,dev,run} '$TAG' / 2>/dev/null | wc -l"
  echo -n "journal (volatile): "
  pct exec $B -- bash -c "journalctl --no-pager 2>/dev/null | grep -c '$TAG'"
}

search "right after the queries"
pct exec $B -- systemctl restart AdGuardHome
sleep 5
search "after restarting AdGuard Home"
pct reboot $B
sleep 20
search "after rebooting the container"
pct exec $B -- sync
echo -n "-- raw volume $LV, matches: "
grep -a -c "$TAG" $LV
echo "journald storage: $(pct exec $B -- bash -c 'ls -d /var/log/journal 2>/dev/null || echo no /var/log/journal')"
echo "querylog files: $(pct exec $B -- bash -c 'ls /opt/AdGuardHome/data/querylog.json* 2>/dev/null | wc -l')"
echo "swap in container: $(pct config $B | grep ^swap)"
