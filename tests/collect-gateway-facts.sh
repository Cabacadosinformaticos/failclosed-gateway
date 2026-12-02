#!/bin/bash
# Collect the facts the gateway documentation quotes. Read-only.
# Run from the laptop (Git Bash on Windows); host and key as in the other tests.
# Never prints the AdGuard password, the users section of the yaml or any key file.

set -euo pipefail

HOST=${PVE_HOST:-root@192.168.1.176}
KEY=${PVE_KEY:-$HOME/.ssh/id_ed25519}
r() { ssh -i "$KEY" -o BatchMode=yes $HOST "$1" </dev/null; }

echo "# $(date -Iseconds) Gateway facts (read-only)"
echo
echo "## Versions and kernel"
echo "vpn-a tailscale: $(r 'sudo pct exec 310 -- tailscale version' | head -1)"
echo "vpn-b tailscale: $(r 'sudo pct exec 311 -- tailscale version' | head -1)"
echo "vpn-b AdGuard Home: $(r 'sudo pct exec 311 -- /opt/AdGuardHome/AdGuardHome --version 2>&1' | head -1)"
echo "vpn-a nft: $(r 'sudo pct exec 310 -- nft --version')"
echo "vpn-b nft: $(r 'sudo pct exec 311 -- nft --version')"
echo "host kernel: $(r 'uname -r')"
echo "vpn-a kernel: $(r 'sudo pct exec 310 -- uname -r')"
echo "vpn-b kernel: $(r 'sudo pct exec 311 -- uname -r')"

echo
echo "## AdGuard Home filter lists (enabled)"
YAML=$(r "sudo pct exec 311 -- cat /opt/AdGuardHome/AdGuardHome.yaml")
FILTERS=$(printf '%s\n' "$YAML" | awk '
  /^filters:/ { inf = 1; next }
  inf && /^[^[:space:]]/ { inf = 0 }
  inf {
    if ($0 ~ /^[[:space:]]*-[[:space:]]/) {
      if (id != "" && en == "true") print id "|" name "|" url
      id = ""; name = ""; url = ""; en = "false"
      if ($0 ~ /enabled:[[:space:]]*true/) en = "true"
      next
    }
    if ($1 == "id:") id = $2
    else if ($1 == "name:") { name = $0; sub(/^[[:space:]]*name:[[:space:]]*/, "", name) }
    else if ($1 == "url:") url = $2
  }
  END { if (id != "" && en == "true") print id "|" name "|" url }
')
if [ -n "$FILTERS" ]; then
  while IFS='|' read -r id name url; do
    [ -n "$id" ] || continue
    count=$(r "sudo pct exec 311 -- sh -c 'grep -cvE \"^[[:space:]]*([#!]|$)\" /opt/AdGuardHome/data/filters/$id.txt 2>/dev/null || true'" | tr -d '\r\n' || true)
    count=${count:-0}
    printf '  id %-3s %-48s rules %-8s %s\n' "$id" "$name" "$count" "$url"
  done <<<"$FILTERS"
else
  echo "  none enabled"
fi
echo "filter directory size: $(r 'sudo pct exec 311 -- du -sh /opt/AdGuardHome/data/filters' | awk '{print $1}')"

echo
echo "## AdGuard Home user rules"
UR=$(printf '%s\n' "$YAML" | awk '/^user_rules:/ { inur = 1; next } inur && /^[^[:space:]]/ { inur = 0 } inur && /^[[:space:]]*-[[:space:]]/ { n++ } END { print n + 0 }')
echo "user_rules entries: $UR"

echo
echo "## Journal"
for c in 310 311; do
  echo "ct $c journald Storage: $(r "sudo pct exec $c -- sh -c 'systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -E ^Storage= | tail -n 1'")"
  echo "ct $c journal sizes: $(r "sudo pct exec $c -- sh -c 'for d in /var/log/journal /run/log/journal; do if [ -d \$d ]; then echo \"\$d=\$(du -sh \$d | cut -f1)\"; else echo \"\$d=absent\"; fi; done'" | tr '\n' ' ')"
  echo "ct $c files in /var/log/journal: $(r "sudo pct exec $c -- sh -c 'find /var/log/journal -type f 2>/dev/null | wc -l'")"
done

echo
echo "## LogFilterPatterns drop-ins in force"
echo "vpn-a tailscaled:"
r "sudo pct exec 310 -- sh -c 'systemctl cat tailscaled | grep LogFilterPatterns || echo none'"
echo "vpn-b tailscaled:"
r "sudo pct exec 311 -- sh -c 'systemctl cat tailscaled | grep LogFilterPatterns || echo none'"
echo "vpn-b AdGuardHome:"
r "sudo pct exec 311 -- sh -c 'systemctl cat AdGuardHome | grep LogFilterPatterns || echo none'"

echo
echo "## nftables rules per table"
for c in 310 311; do
  echo "ct $c:"
  r "sudo pct exec $c -- nft -a list ruleset 2>/dev/null" | awk '/^table /{ t = $2 " " $3; n[t] += 0 } /handle [0-9]+/{ n[t]++ } END { for (x in n) printf "  %6d  %s\n", n[x], x }' | sort -k2
done
