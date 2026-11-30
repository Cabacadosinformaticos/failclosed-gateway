#!/bin/bash
# Test 20: the gateway against the alternatives, measured from the same client.
# Setups: "gateway" (vpn-a as exit node), "mullvad-node" (the Mullvad exit node of the Tailscale
# add-on chosen directly on the client, no gateway) and "no-vpn" (no exit node, the ISP line).
# Three interleaved rounds so a passing change in the line does not favour one setup. The tailnet
# DNS stays on in every setup (that is how the tailnet is configured), so an unfiltered reference
# is taken once by asking 1.1.1.1 directly for the same ad and tracker hosts.
# Run on the client (Git Bash on Windows). Restores vpn-a as exit node at the end.

DIR=$(cd "$(dirname "$0")" && pwd)
TS="/c/Program Files/Tailscale/tailscale.exe"
HOSTS="$DIR/../results/outputs/2026-11-15_test07_turtlecute-hosts.txt"
MULLVAD=pt-lis-wg-201.mullvad.ts.net

use() {
  "$TS" set --exit-node="$1" --exit-node-allow-lan-access=true
  sleep 8
}
measure() { python "$(cygpath -w "$DIR/test20-measure.py")" "$1" "$(cygpath -w "$HOSTS")"; }

echo "# $(date -Iseconds) Test 20, comparison of setups"
for round in 1 2 3; do
  use vpn-a;     measure gateway
  use $MULLVAD;  measure mullvad-node
  use "";        measure no-vpn
done
use $MULLVAD
python "$(cygpath -w "$DIR/test20-reference.py")" "$(cygpath -w "$HOSTS")"
use vpn-a
echo "# restored exit node: $("$TS" status | grep -c 'exit node' ) line(s) with an active exit node"
