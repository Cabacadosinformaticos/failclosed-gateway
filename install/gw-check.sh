#!/usr/bin/env bash
# shellcheck disable=SC2310
# ct_exec and the awk helpers are called from if conditions on purpose: their exit status
# is the check result, and none of them relies on set -e inside its own body.
#
# install/gw-check.sh: read-only health check for the gateway.
#
# Run it on the Proxmox VE host as root, from the repository checkout. It prints one
# [pass], [warn] or [fail] line per check and a summary, exits 0 when nothing failed,
# changes nothing and never prints a secret.
#
#   bash install/gw-check.sh [--ct-a ID] [--ct-b ID] [--pre-login]
#
# --pre-login skips the checks that need a finished Tailscale login (BackendState, public
# exit address, Mullvad exit and AdGuard Home filtering). The installer uses it at the end.
set -Eeuo pipefail

CT_A=310
CT_B=311
PRE_LOGIN=false
PASS=0
WARN=0
FAIL=0

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
A_CONF="$REPO_DIR/gateway/ct-310-vpn-a/etc/nftables.conf"

usage() {
    cat <<EOF
Usage: bash install/gw-check.sh [options]

  --ct-a ID     vpn-a container id (default 310)
  --ct-b ID     vpn-b container id (default 311)
  --pre-login   skip the checks that need a finished Tailscale login
  -h, --help    show this help
EOF
}

pass() { printf '[pass] %s\n' "$*"; PASS=$((PASS + 1)); }
warn() { printf '[warn] %s\n' "$*"; WARN=$((WARN + 1)); }
info() { printf '[info] %s\n' "$*"; }
fail() { printf '[fail] %s\n' "$*"; FAIL=$((FAIL + 1)); }

summary() {
    printf 'SUMMARY: %d passed, %d warnings, %d failed\n' "$PASS" "$WARN" "$FAIL"
}

need_value() { # option name, remaining args
    [ "$2" -ge 2 ] || { printf '[fail] %s needs a value\n' "$1" >&2; exit 2; }
}

while [ $# -gt 0 ]; do
    case $1 in
        --ct-a) need_value "$1" $#; CT_A=$2; shift 2 ;;
        --ct-b) need_value "$1" $#; CT_B=$2; shift 2 ;;
        --pre-login) PRE_LOGIN=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) printf '[fail] unknown option: %s (try --help)\n' "$1" >&2; exit 2 ;;
    esac
done

for id in "$CT_A" "$CT_B"; do
    [[ $id =~ ^[0-9]+$ ]] || { printf '[fail] container id must be numeric: %s\n' "$id" >&2; exit 2; }
done

ct_exec() { # container id, command and arguments
    local id=$1
    shift
    pct exec "$id" -- "$@"
}

# ---------------------------------------------------------------- set inspection
set_count() { # container, set
    ct_exec "$1" nft list set inet gw "$2" 2>/dev/null | awk '
        /elements = \{/ { inside = 1; sub(/.*elements = \{/, "") }
        !inside { next }
        {
            line = $0
            sub(/\}.*/, "", line)
            n = split(line, parts, ",")
            for (i = 1; i <= n; i++) {
                gsub(/[[:space:]]/, "", parts[i])
                if (parts[i] != "") count++
            }
            if ($0 ~ /\}/) exit
        }
        END { print count + 0 }
    '
}

static_count() { # ruleset file, marker name; intervals after auto-merge
    # The sets use auto-merge, so nft collapses adjacent entries (1.0.0.1, 1.0.0.2,
    # 1.0.0.3 prints as one range). Count the merged intervals here so the comparison
    # with nft's element count is meaningful; the textual count would be larger.
    local count
    count=$(awk -v begin="# BEGIN $2" -v end="# END $2" '
        function ip_to_int(text,   n, octets, i, value) {
            n = split(text, octets, ".")
            if (n != 4) return -1
            value = 0
            for (i = 1; i <= n; i++) {
                if (octets[i] !~ /^[0-9]+$/) return -1
                value = value * 256 + octets[i]
            }
            return value
        }
        index($0, begin) > 0 { inside = 1; next }
        index($0, end) > 0 { inside = 0; exit }
        !inside { next }
        {
            line = $0
            sub(/#.*/, "", line)
            gsub(/,/, " ", line)
            sub(/^[ \t]+/, "", line)
            n = split(line, token, /[ \t]+/)
            for (i = 1; i <= n; i++) {
                if (token[i] == "") continue
                split(token[i], part, "/")
                prefix = (2 in part) ? part[2] + 0 : 32
                if (prefix < 1 || prefix > 32) continue
                base = ip_to_int(part[1])
                if (base < 0) continue
                size = 2 ^ (32 - prefix)
                start = int(base / size) * size
                print start, start + size - 1
            }
        }
    ' "$1" | sort -n -k1,1 | awk '
        NR == 1 { count = 1; end = $2; next }
        $1 <= end + 1 { if ($2 > end) end = $2; next }
        { count++; end = $2 }
        END { print count + 0 }
    ')
    printf '%s' "${count:-0}"
}

# ---------------------------------------------------------------- checks
check_firewall() { # container
    local id=$1 chain missing=""
    if ! ct_exec "$id" systemctl is-active --quiet nftables 2>/dev/null; then
        fail "CT $id: nftables.service is not active"
        return
    fi
    pass "CT $id: nftables.service is active"

    for chain in input forward output; do
        if ! ct_exec "$id" nft list chain inet gw "$chain" 2>/dev/null | grep -q 'policy drop'; then
            missing="$missing $chain"
        fi
    done
    if [ -z "$missing" ]; then
        pass "CT $id: table inet gw drops input, forward and output"
    else
        fail "CT $id: table inet gw has no drop policy on:$missing"
    fi
}

check_units() { # container
    local id=$1 unit missing=""
    local -a units=()
    if [ "$id" = "$CT_A" ]; then
        units=(gw-ts-update.timer gw-doh-update.timer gw-routing gw-shaping)
    else
        units=(gw-ts-update.timer AdGuardHome)
        # The WireGuard variant has no gw-exitwatch: it cannot move between additive nodes.
        if ct_exec "$id" test -e /etc/wireguard/wg0.conf 2>/dev/null; then
            units+=(wg-quick@wg0)
        else
            units+=(gw-exitwatch)
        fi
    fi
    for unit in "${units[@]}"; do
        if ! ct_exec "$id" systemctl is-enabled --quiet "$unit" 2>/dev/null; then
            missing="$missing $unit"
        fi
    done
    if [ -z "$missing" ]; then
        pass "CT $id: expected units enabled (${units[*]})"
    else
        fail "CT $id: units not enabled:$missing"
    fi
}

check_set_sizes() {
    local doh_static ts_static count live
    # Compare against the ruleset vpn-a actually loads; the checkout copy is only a fallback
    # (the script may run from a copy outside the checkout, or the file may be edited live).
    live=$(mktemp)
    if $A_UP && ct_exec "$CT_A" cat /etc/nftables.conf > "$live" 2>/dev/null && [ -s "$live" ]; then
        A_CONF=$live
    fi
    doh_static=$(static_count "$A_CONF" doh-static)
    ts_static=$(static_count "$A_CONF" ts-static)
    rm -f "$live"

    if [ "$doh_static" -eq 0 ]; then
        warn "cannot read the doh-static block from $A_CONF"
    elif $A_UP; then
        count=$(set_count "$CT_A" doh_v4)
        if [ "$count" -ge "$doh_static" ] && [ "$count" -gt 0 ]; then
            pass "CT $CT_A: doh_v4 has $count entries (at least the $doh_static static intervals)"
        else
            fail "CT $CT_A: doh_v4 has $count entries, expected at least the $doh_static static intervals"
        fi
    fi

    if [ "$ts_static" -eq 0 ]; then
        warn "cannot read the ts-static block from $A_CONF"
        return
    fi
    if $A_UP; then
        count=$(set_count "$CT_A" ts_v4)
        if [ "$count" -lt "$ts_static" ]; then
            fail "CT $CT_A: ts_v4 has $count entries, expected at least the $ts_static control blocks"
        elif [ "$count" -eq "$ts_static" ]; then
            warn "CT $CT_A: ts_v4 has only the $ts_static control blocks; DERP relays appear after the Tailscale login and the next gw-ts-update run"
        else
            pass "CT $CT_A: ts_v4 has $count entries"
        fi
    fi
    if $B_UP; then
        count=$(set_count "$CT_B" ts_v4)
        if [ "$count" -lt "$ts_static" ]; then
            fail "CT $CT_B: ts_v4 has $count entries, expected at least the $ts_static control blocks"
        elif [ "$count" -eq "$ts_static" ]; then
            warn "CT $CT_B: ts_v4 has only the $ts_static control blocks; DERP relays appear after the Tailscale login and the next gw-ts-update run"
        else
            pass "CT $CT_B: ts_v4 has $count entries"
        fi
    fi
}

check_backend_state() {
    local id
    for id in "$CT_A" "$CT_B"; do
        # No pipe into grep -q: vpn-b's status is about 800 kB with the Mullvad peers, grep -q
        # stops at the first match and, with pipefail, the writer's SIGPIPE reads as a failure.
        local status
        status=$(ct_exec "$id" tailscale status --json 2>/dev/null || true)
        if grep -q '"BackendState"[[:space:]]*:[[:space:]]*"Running"' <<< "$status"; then
            pass "CT $id: tailscaled is Running"
        else
            fail "CT $id: tailscaled is not Running (check tailscale status)"
        fi
    done
}

check_public_exit() {
    local host_ip exit_ip
    host_ip=$(curl -fsS --max-time 15 https://am.i.mullvad.net/ip 2>/dev/null |
        tr -d '[:space:]' || true)
    exit_ip=$(ct_exec "$CT_B" curl -fsS --max-time 15 https://am.i.mullvad.net/ip 2>/dev/null |
        tr -d '[:space:]' || true)
    if [ -z "$host_ip" ] || [ -z "$exit_ip" ]; then
        warn "public exit address: could not compare (an address lookup failed)"
        return
    fi
    if [ "$host_ip" = "$exit_ip" ]; then
        fail "vpn-b exits from the host's own public address; traffic is not going through the tunnel"
    else
        # The host's address is the home connection: compared, never printed.
        pass "public exit address: vpn-b $exit_ip differs from the host's own address"
    fi
}

check_mullvad_exit() {
    local json
    json=$(ct_exec "$CT_B" curl -fsS --max-time 15 https://am.i.mullvad.net/json 2>/dev/null || true)
    if grep -q '"mullvad_exit_ip"[[:space:]]*:[[:space:]]*true' <<< "$json"; then
        pass "vpn-b reports a Mullvad exit address"
    elif ct_exec "$CT_B" test -e /etc/wireguard/wg0.conf 2>/dev/null; then
        warn "vpn-b does not report a Mullvad exit address; expected with a non-Mullvad WireGuard provider"
    else
        fail "vpn-b does not report a Mullvad exit address"
    fi
}

resolve_ipv4() { # container, name
    local id=$1 name=$2
    if ct_exec "$id" sh -c 'command -v dig >/dev/null 2>&1'; then
        ct_exec "$id" dig +short +time=2 +tries=1 "$name" A @127.0.0.1 2>/dev/null || true
    elif ct_exec "$id" sh -c 'command -v nslookup >/dev/null 2>&1'; then
        ct_exec "$id" nslookup -type=A "$name" 127.0.0.1 2>/dev/null |
            awk '/^Address: / { print $2 }' || true
    elif ct_exec "$id" sh -c 'command -v host >/dev/null 2>&1'; then
        ct_exec "$id" host -t A "$name" 127.0.0.1 2>/dev/null |
            awk '{ print $NF }' || true
    else
        ct_exec "$id" getent ahostsv4 "$name" 2>/dev/null |
            awk '{ print $1 }' || true
    fi
}

blocked_name() { # vmid, name: true when every answer is a null address
    local out ip
    out=$(resolve_ipv4 "$1" "$2")
    [ -n "$out" ] || return 0
    while IFS= read -r ip; do
        [ -n "$ip" ] || continue
        case $ip in
            0.0.0.0|::) ;;
            *) return 1 ;;
        esac
    done <<< "$out"
}

check_adguard() {
    local out ip blocked profile upstream
    profile=$(ct_exec "$CT_B" sed -n 's/^FILTER_PROFILE=//p' /etc/gw/dns.conf 2>/dev/null || true)
    upstream=$(ct_exec "$CT_B" sed -n 's/^UPSTREAM=//p' /etc/gw/dns.conf 2>/dev/null || true)
    info "AdGuard Home block lists: ${profile:-not recorded}, upstream: ${upstream:-not recorded}"
    # Every profile keeps the DoH list, which stops clients from bypassing the gateway's DNS.
    if blocked_name "$CT_B" dns.google; then
        pass "AdGuard Home blocks the DoH resolver dns.google"
    else
        fail "AdGuard Home did not block dns.google (DoH list missing?)"
    fi
    if [ "$profile" = none ]; then
        info "profile none: ads and trackers are not blocked on purpose, doubleclick.net not checked"
    else
        out=$(resolve_ipv4 "$CT_B" doubleclick.net)
        blocked=true
        if [ -n "$out" ]; then
            while IFS= read -r ip; do
                [ -n "$ip" ] || continue
                case $ip in
                    0.0.0.0|::) ;;
                    *) blocked=false ;;
                esac
            done <<< "$out"
        fi
        if [ "$blocked" = true ]; then
            pass "AdGuard Home blocks doubleclick.net"
        else
            fail "AdGuard Home did not block doubleclick.net"
        fi
    fi

    out=$(resolve_ipv4 "$CT_B" example.com)
    if [ -n "$out" ] && ! printf '%s\n' "$out" | grep -qx '0.0.0.0'; then
        pass "AdGuard Home resolves example.com"
    else
        fail "AdGuard Home did not resolve example.com"
    fi
}

# ---------------------------------------------------------------- main
if [ "$(id -u)" -ne 0 ]; then
    fail "run as root on the Proxmox VE host"
    summary
    exit 1
fi
if ! command -v pct >/dev/null 2>&1; then
    fail "pct not found: this is not a Proxmox VE host"
    summary
    exit 1
fi

A_UP=false
B_UP=false
if pct status "$CT_A" 2>/dev/null | grep -q 'status: running'; then
    pass "CT $CT_A is running"
    A_UP=true
else
    fail "CT $CT_A is not running"
fi
if pct status "$CT_B" 2>/dev/null | grep -q 'status: running'; then
    pass "CT $CT_B is running"
    B_UP=true
else
    fail "CT $CT_B is not running"
fi

if $A_UP; then
    check_firewall "$CT_A"
    check_units "$CT_A"
fi
if $B_UP; then
    check_firewall "$CT_B"
    check_units "$CT_B"
fi
check_set_sizes

if ! $PRE_LOGIN; then
    if $A_UP && $B_UP; then
        check_backend_state
        check_public_exit
        check_mullvad_exit
        check_adguard
    else
        warn "login checks skipped because a container is not running"
    fi
fi

summary
printf 'Client-side leak test: bash tests/test18-leak-sweep.sh\n'
if [ "$FAIL" -ne 0 ]; then
    exit 1
fi
exit 0
