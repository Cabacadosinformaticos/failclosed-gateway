#!/bin/bash
# Test 10: no client DNS activity is written to vpn-b's disk.
# Run on the Proxmox host as root. Queries unique canary names through AdGuard Home,
# restarts the service, reboots the container, then searches the files and the raw volume.
# grep -a makes binary files searchable; occurrences are counted with grep -o | wc -l.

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
  pct exec $B -- bash -c "grep -ral --exclude-dir={proc,sys,dev,run} '$TAG' / 2>/dev/null | wc -l"
  echo -n "journal occurrences: "
  pct exec $B -- bash -c "journalctl --no-pager 2>/dev/null | grep -ao '$TAG' | wc -l"
}

search "right after the queries"
pct exec $B -- systemctl restart AdGuardHome
sleep 5
search "after restarting AdGuard Home"
pct reboot $B
sleep 20
search "after rebooting the container"
pct exec $B -- sync
echo -n "-- raw volume $LV, occurrences: "
grep -ao "$TAG" "$LV" | wc -l
echo "journald storage: $(pct exec $B -- bash -c 'systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -E ^Storage= | tail -n 1')"
echo "files in /var/log/journal: $(pct exec $B -- bash -c 'find /var/log/journal -type f 2>/dev/null | wc -l')"
echo "journal directories:"
pct exec $B -- bash -c 'for d in /var/log/journal /run/log/journal; do if [ -d "$d" ]; then echo "  $d: $(du -sh "$d" | cut -f1)"; else echo "  $d: absent"; fi; done'
echo "querylog files: $(pct exec $B -- bash -c 'ls /opt/AdGuardHome/data/querylog.json* 2>/dev/null | wc -l')"
echo "swap in container: $(pct config $B | grep ^swap)"
