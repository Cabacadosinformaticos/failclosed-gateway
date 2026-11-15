#!/bin/bash
# Test 11 (single-client part): latency through the gateway while idle and while a download
# and an upload saturate it. Run on the client (Git Bash on Windows) with vpn-a as exit node.
# Usage: test11-latency-under-load.sh <label>

LABEL=${1:-run}
TARGET=1.1.1.1
TMP=$(mktemp -d)

stats() { grep -oE "Minimum = [0-9]+ms, Maximum = [0-9]+ms, Average = [0-9]+ms|Lost = [0-9]+"; }

echo "## $LABEL ($(date -Iseconds))"
echo -n "idle:          "; ping -n 15 $TARGET | stats | tr '\n' ' '; echo

curl.exe -sS -o NUL -m 30 https://proof.ovh.net/files/1Gb.dat &
D=$!
sleep 3
echo -n "download load: "; ping -n 15 $TARGET | stats | tr '\n' ' '; echo
wait $D 2>/dev/null

head -c 150000000 /dev/zero > "$TMP/up.bin"
curl.exe -sS -o NUL -m 30 --data-binary "@$TMP/up.bin" https://speed.cloudflare.com/__up &
U=$!
sleep 3
echo -n "upload load:   "; ping -n 15 $TARGET | stats | tr '\n' ' '; echo
wait $U 2>/dev/null
rm -rf "$TMP"
