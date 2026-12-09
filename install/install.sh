#!/usr/bin/env bash
# Build the whole gateway on a Proxmox VE 9 host: transit bridge, containers, packages,
# gateway/ files and services. No Tailscale login, no auth keys, no printed AdGuard password.
set -Eeuo pipefail

# ---------------------------------------------------------------- defaults
CT_A=310
CT_B=311
IP_A=192.168.1.24
IP_B=192.168.1.25
GATEWAY=192.168.1.1
LAN_BRIDGE=vmbr0
TRANSIT_BRIDGE=vmbr9
STORAGE=local-lvm
ASSUME_YES=false
DRY_RUN=false
FORCE_NETWORK=false
ALLOW_UNVERIFIED=false
CURRENT_STEP="preflight"
ADMIN_HOSTS_EXTRA=()
INSTALLED_HOST_FILES=()
BRIDGE_BACKUP=""
BRIDGE_ADDED=false

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEMPLATE=""
A_AGH_EXAMPLE="gateway/ct-311-vpn-b/opt/AdGuardHome/AdGuardHome.yaml.example"
TS_REPO_KEY=https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg
TS_REPO_LINE='deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian trixie main'
# ---------------------------------------------------------------- output
msg() { printf '%s\n' "$*"; }
ok() { printf '[ok] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*"; }
die() { printf '[error] %s\n' "$*" >&2; exit 1; }

# Unexpected failures leave a half-built deployment behind. On any non-zero exit, including
# the explicit die paths, print the step, undo the bridge stanza if this run appended it, and
# list the host files and containers a retry has to clean up.
on_exit() {
    local status=$?
    if [ "$status" -eq 0 ] || $DRY_RUN; then
        return 0
    fi
    printf '[error] failed during: %s (exit %d)\n' "$CURRENT_STEP" "$status" >&2
    if $BRIDGE_ADDED && [ -n "$BRIDGE_BACKUP" ] && [ -e "$BRIDGE_BACKUP" ]; then
        printf '[error] restoring /etc/network/interfaces from %s\n' "$BRIDGE_BACKUP" >&2
        cp -a "$BRIDGE_BACKUP" /etc/network/interfaces ||
            printf '[error] could not restore /etc/network/interfaces from %s\n' "$BRIDGE_BACKUP" >&2
        ifreload -a || printf '[error] ifreload -a failed after restoring the interfaces file\n' >&2
    fi
    local id
    for id in "$CT_A" "$CT_B"; do
        if [ -e "/etc/pve/lxc/${id}.conf" ]; then
            printf '[error] clean up CT %s before retrying: pct stop %s; pct destroy %s\n' \
                "$id" "$id" "$id" >&2
        fi
    done
    if [ "${#INSTALLED_HOST_FILES[@]}" -gt 0 ]; then
        printf '[error] host files installed by this run:\n' >&2
        printf '          %s\n' "${INSTALLED_HOST_FILES[@]}" >&2
    fi
    return 0
}
trap on_exit EXIT

confirm() { # prompt text; returns 1 on no
    if $ASSUME_YES || $DRY_RUN; then
        return 0
    fi
    local answer
    printf '%s [y/N] ' "$1"
    read -r answer || return 1
    case $answer in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

run() { # print in dry-run, execute otherwise
    if $DRY_RUN; then
        printf '  [dry-run] %s\n' "$*"
        return 0
    fi
    "$@"
}

ct_sh() { # vmid, shell script
    local ct=$1 script=$2
    if $DRY_RUN; then
        printf '  [dry-run] pct exec %s -- bash -c:\n' "$ct"
        printf '%s\n' "$script" | sed 's/^/    /'
        return 0
    fi
    pct exec "$ct" -- bash -c "$script"
}

ct_write() { # vmid, mode, path; content on stdin
    local ct=$1 mode=$2 path=$3
    if $DRY_RUN; then
        printf '  [dry-run] write %s in CT %s (mode %s):\n' "$path" "$ct" "$mode"
        sed 's/^/    /'
        return 0
    fi
    local data dir
    data=$(base64 -w0)
    dir=$(dirname "$path")
    pct exec "$ct" -- bash -c "mkdir -p '$dir' && printf '%s' '$data' | base64 -d > '$path' && chmod '$mode' '$path'"
    ok "wrote $path in CT $ct"
}

push_file() { # vmid, source, destination, mode
    local ct=$1 src=$2 dst=$3 mode=$4
    if $DRY_RUN; then
        printf '  [dry-run] pct exec %s -- mkdir -p %s\n' "$ct" "$(dirname "$dst")"
        printf '  [dry-run] pct push %s %s %s --perms %s\n' "$ct" "${src#"$REPO_DIR/"}" "$dst" "$mode"
        return 0
    fi
    pct exec "$ct" -- mkdir -p "$(dirname "$dst")"
    pct push "$ct" "$src" "$dst" --perms "$mode"
}

push_tree() { # vmid, repository-relative dir, optional relative file to skip
    local ct=$1 src=$2 skip=${3:-} f rel mode
    while IFS= read -r -d '' f; do
        rel=${f#"$REPO_DIR/$src/"}
        if [ -n "$skip" ] && [ "$rel" = "$skip" ]; then
            continue
        fi
        # The helper binaries must stay executable even on a checkout with loose modes.
        case $rel in
            usr/local/sbin/*) mode=755 ;;
            *) mode=$(stat -c '%a' "$f") ;;
        esac
        push_file "$ct" "$f" "/$rel" "$mode"
    done < <(find "$REPO_DIR/$src" -type f -print0)
}

wait_for_ct() { # vmid: wait until init has configured eth0
    $DRY_RUN && return 0
    local _
    for _ in $(seq 1 60); do
        pct exec "$1" -- sh -c 'ip -4 addr show dev eth0 | grep -q "inet "' >/dev/null 2>&1 &&
            return 0
        sleep 2
    done
    die "CT $1 did not get an address on eth0"
}
# ---------------------------------------------------------------- options
usage() {
    cat <<EOF
Usage: bash install/install.sh [options]

  --ct-a ID            vpn-a container id (default $CT_A)
  --ct-b ID            vpn-b container id (default $CT_B)
  --ip-a ADDR          vpn-a LAN address (default $IP_A)
  --ip-b ADDR          vpn-b LAN address (default $IP_B)
  --gateway ADDR       LAN gateway (default $GATEWAY)
  --lan-bridge NAME    LAN bridge (default $LAN_BRIDGE)
  --transit-bridge NAME  empty bridge between the containers (default $TRANSIT_BRIDGE)
  --storage NAME       storage for the container root filesystems (default $STORAGE)
  --admin-host IP      also allow AdGuard admin access from IP (repeatable); the
                       host's own LAN address is always allowed
  --allow-unverified   install AdGuard Home even when no release checksum can be
                       verified (the SHA-256 is still printed)
  --force-network      allow addresses outside 192.168.1.0/24 (edit gateway/ first)
  --yes                do not ask for confirmation
  --dry-run            print every command and change nothing; also skips the root
                       and pveversion checks
  -h, --help           show this help
EOF
}

need_value() { # option name, remaining args
    [ "$2" -ge 2 ] || die "$1 needs a value"
}

while [ $# -gt 0 ]; do
    case $1 in
        --ct-a) need_value "$1" $#; CT_A=$2; shift 2 ;;
        --ct-b) need_value "$1" $#; CT_B=$2; shift 2 ;;
        --ip-a) need_value "$1" $#; IP_A=$2; shift 2 ;;
        --ip-b) need_value "$1" $#; IP_B=$2; shift 2 ;;
        --gateway) need_value "$1" $#; GATEWAY=$2; shift 2 ;;
        --lan-bridge) need_value "$1" $#; LAN_BRIDGE=$2; shift 2 ;;
        --transit-bridge) need_value "$1" $#; TRANSIT_BRIDGE=$2; shift 2 ;;
        --storage) need_value "$1" $#; STORAGE=$2; shift 2 ;;
        --admin-host) need_value "$1" $#; ADMIN_HOSTS_EXTRA+=("$2"); shift 2 ;;
        --allow-unverified) ALLOW_UNVERIFIED=true; shift ;;
        --force-network) FORCE_NETWORK=true; shift ;;
        --yes) ASSUME_YES=true; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

ipv4_valid() {
    local ip=$1 o
    [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS=.
    for o in $ip; do
        [ "$o" -le 255 ] || return 1
    done
}
# ---------------------------------------------------------------- preflight
id_exists() { # id: already used by an LXC, a VM, or any guest in the cluster vmlist
    local id=$1
    [ -e "/etc/pve/lxc/${id}.conf" ] && return 0
    [ -e "/etc/pve/qemu-server/${id}.conf" ] && return 0
    if [ -r /etc/pve/.vmlist ] &&
        grep -qE "\"${id}\"[[:space:]]*:|^[[:space:]]*${id}[[:space:]]*:" /etc/pve/.vmlist; then
        return 0
    fi
    return 1
}

ip_used_by_guest() { # address: already in a container network line
    local ip=$1 f
    for f in /etc/pve/lxc/*.conf; do
        [ -e "$f" ] || continue
        if grep -v '^[[:space:]]*#' "$f" | grep -qF "ip=${ip}/"; then
            return 0
        fi
    done
    return 1
}

storage_active() { # storage name
    local status
    status=$(pvesm status --storage "$1" 2>/dev/null | awk 'NR == 2 { print $3 }' || true)
    [ "$status" = active ]
}

bridge_defined() { # bridge name: in the main file or in an interfaces.d snippet
    local bridge=$1 f
    if grep -qE "^iface[[:space:]]+${bridge}[[:space:]]" /etc/network/interfaces 2>/dev/null; then
        return 0
    fi
    for f in /etc/network/interfaces.d/*; do
        [ -e "$f" ] || continue
        if grep -qE "^iface[[:space:]]+${bridge}[[:space:]]" "$f" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

bridge_stanza_file() { # bridge name: file that holds its iface stanza
    local bridge=$1 f
    if grep -qE "^iface[[:space:]]+${bridge}[[:space:]]" /etc/network/interfaces 2>/dev/null; then
        printf '%s\n' /etc/network/interfaces
        return 0
    fi
    for f in /etc/network/interfaces.d/*; do
        [ -e "$f" ] || continue
        if grep -qE "^iface[[:space:]]+${bridge}[[:space:]]" "$f" 2>/dev/null; then
            printf '%s\n' "$f"
            return 0
        fi
    done
    return 1
}

CURRENT_STEP="preflight checks"
if $DRY_RUN; then
    msg "dry run: skipping the root and pveversion host checks"
else
    [ "$(id -u)" -eq 0 ] || die "run as root on the Proxmox VE host"
    command -v pveversion >/dev/null 2>&1 || die "pveversion not found: this is not a Proxmox VE host"
    pveversion >/dev/null 2>&1 || die "pveversion failed: this is not a Proxmox VE host"
fi

[[ $CT_A =~ ^[0-9]+$ ]] && [ "$CT_A" -ge 100 ] || die "--ct-a must be a container id of 100 or more"
[[ $CT_B =~ ^[0-9]+$ ]] && [ "$CT_B" -ge 100 ] || die "--ct-b must be a container id of 100 or more"
[ "$CT_A" != "$CT_B" ] || die "--ct-a and --ct-b must differ"
for ip in "$IP_A" "$IP_B" "$GATEWAY"; do
    ipv4_valid "$ip" || die "not a valid IPv4 address: $ip"
done
for ip in "${ADMIN_HOSTS_EXTRA[@]}"; do
    ipv4_valid "$ip" || die "not a valid --admin-host address: $ip"
done
[ "$IP_A" != "$IP_B" ] || die "--ip-a and --ip-b must differ"
[ "$LAN_BRIDGE" != "$TRANSIT_BRIDGE" ] || die "the LAN and transit bridges must differ"
ip link show "$LAN_BRIDGE" >/dev/null 2>&1 || die "LAN bridge $LAN_BRIDGE does not exist"

# The host's own address on the LAN bridge is the first address the firewall admits for
# administration. Extra addresses come from --admin-host.
HOST_LAN_IP=$(ip -4 -o addr show dev "$LAN_BRIDGE" 2>/dev/null |
    awk 'NR == 1 { sub(/\/.*/, "", $4); print $4 }')
[ -n "$HOST_LAN_IP" ] || die "no IPv4 address found on $LAN_BRIDGE"
ADMIN_HOSTS_NFT="$HOST_LAN_IP"
for ip in "${ADMIN_HOSTS_EXTRA[@]}"; do
    case ", $ADMIN_HOSTS_NFT," in
        *", $ip,"*) ;;
        *) ADMIN_HOSTS_NFT="$ADMIN_HOSTS_NFT, $ip" ;;
    esac
done

# gateway/ hardcodes a 192.168.1.0/24 LAN. Require an explicit opt-in after editing it.
if ! $FORCE_NETWORK; then
    for ip in "$IP_A" "$IP_B" "$GATEWAY"; do
        case $ip in
            192.168.1.*) ;;
            *) die "IP $ip is outside 192.168.1.0/24; edit gateway/ for your LAN and pass --force-network" ;;
        esac
    done
fi

[ -d "$REPO_DIR/gateway" ] || die "run this script from a repository checkout (gateway/ not found)"
for d in gateway/common gateway/ct-310-vpn-a gateway/ct-311-vpn-b gateway/host; do
    [ -d "$REPO_DIR/$d" ] || die "missing directory in checkout: $d"
done

# The vmlist covers VMs and guests on other cluster nodes, not just local LXC configs.
for ct in "$CT_A" "$CT_B"; do
    if id_exists "$ct"; then
        die "LXC or VM id $ct already exists; remove it or choose other ids"
    fi
done

# The transit bridge must be empty: a guest on it would sit in the middle of the tunnel path.
transit_users=$(grep -hE "bridge=${TRANSIT_BRIDGE}([,[:space:]]|$)" \
    /etc/pve/lxc/*.conf /etc/pve/qemu-server/*.conf 2>/dev/null |
    grep -v '^[[:space:]]*#' || true)
if [ -n "$transit_users" ]; then
    die "$TRANSIT_BRIDGE is already used by a guest; pass a free --transit-bridge"
fi

for ip in "$IP_A" "$IP_B"; do
    if ip_used_by_guest "$ip"; then
        die "IP $ip is already configured on an existing container; choose a free address"
    fi
done
if command -v ping >/dev/null 2>&1; then
    for ip in "$IP_A" "$IP_B"; do
        if ping -c 1 -W 1 "$ip" >/dev/null 2>&1; then
            die "IP $ip answers ping; choose a free address with --ip-a/--ip-b"
        fi
    done
else
    warn "ping not found; skipping the address-in-use probe"
fi

# Template storages hold vztmpl content and are often not the rootfs storage.
storage_active "$STORAGE" || die "storage $STORAGE is not active; check pvesm status"
TPL_STORAGE=$(pvesm status --content vztmpl 2>/dev/null |
    awk 'NR > 1 && $3 == "active" { print $1; exit }' || true)
[ -n "$TPL_STORAGE" ] || die "no active storage with vztmpl content; add one before running"
storage_active "$TPL_STORAGE" || die "template storage $TPL_STORAGE is not active; check pvesm status"

# ---------------------------------------------------------------- plan
CURRENT_STEP="confirmation"
msg "=== Plan ========================================================"
msg "  vpn-a  CT $CT_A  ${IP_A}/24 gw $GATEWAY, transit 10.99.0.1/30 on $TRANSIT_BRIDGE"
msg "  vpn-b  CT $CT_B  ${IP_B}/24 gw $GATEWAY, transit 10.99.0.2/30 on $TRANSIT_BRIDGE"
msg "  Debian 13 standard amd64 template from $TPL_STORAGE (downloaded if missing), rootfs $STORAGE:8G"
msg "  unprivileged, nesting=1, /dev/net/tun, nameservers 10.99.0.2 and 127.0.0.1"
msg "  vpn-a services nftables, udp-gro-forwarding, gw-routing, gw-shaping"
msg "  vpn-b services nftables, udp-gro-forwarding, AdGuardHome, gw-exitwatch (enabled, not started)"
msg "  host $TRANSIT_BRIDGE bridge stanza, gateway/host files, the fstrim timer"
msg "  firewall administration from $ADMIN_HOSTS_NFT (host $LAN_BRIDGE address plus --admin-host)"
msg "  packages nftables, curl, ca-certificates, ethtool, unattended-upgrades, tailscale,"
msg "           plus python3-minimal, apache2-utils and AdGuard Home on vpn-b"
msg "=================================================================="
if $FORCE_NETWORK; then
    warn "--force-network given: gateway/ still assumes 192.168.1.0/24 until you edit it"
fi

confirm "Create the containers and install the gateway?" || die "aborted by the user"
$DRY_RUN && warn "dry run: no host, container or network change will be made"
# ---------------------------------------------------------------- host: transit bridge and tun
CURRENT_STEP="host transit bridge"
BRIDGE_STANZA=$(printf 'auto %s\niface %s inet manual\n\tbridge-ports none\n\tbridge-stp off\n\tbridge-fd 0' \
    "$TRANSIT_BRIDGE" "$TRANSIT_BRIDGE")

if bridge_defined "$TRANSIT_BRIDGE"; then
    # An existing bridge is reused only when it is empty and addressless. A bridge with
    # ports or an address would put other traffic in the middle of the tunnel path.
    IFACE_FILE=$(bridge_stanza_file "$TRANSIT_BRIDGE" || true)
    [ -n "$IFACE_FILE" ] || die "$TRANSIT_BRIDGE is defined but its stanza was not found"
    STANZA=$(awk -v dev="$TRANSIT_BRIDGE" '
        /^iface[[:space:]]/ { inblock = ($1 == "iface" && $2 == dev) }
        inblock { print }
    ' "$IFACE_FILE")
    case $STANZA in
        *"bridge-ports none"*) ;;
        *) die "$TRANSIT_BRIDGE in $IFACE_FILE lacks 'bridge-ports none'; make it an empty bridge or pass another --transit-bridge" ;;
    esac
    if printf '%s\n' "$STANZA" | grep -qE '^[[:space:]]*address[[:space:]]'; then
        die "$TRANSIT_BRIDGE in $IFACE_FILE has an address; the transit bridge must have none"
    fi
    ok "$TRANSIT_BRIDGE is already configured as an empty, addressless bridge"
    if ! ip link show "$TRANSIT_BRIDGE" >/dev/null 2>&1; then
        warn "$TRANSIT_BRIDGE is defined but the link is missing; reloading host networking"
        run ifreload -a
    fi
else
    msg "Host networking change, to be appended to /etc/network/interfaces:"
    printf '%s\n' "$BRIDGE_STANZA" | sed 's/^/  /'
    confirm "Add $TRANSIT_BRIDGE and reload host networking?" ||
        die "aborted by the user at the bridge step"
    if $DRY_RUN; then
        printf '  [dry-run] cp -a /etc/network/interfaces /etc/network/interfaces.bak-YYYYmmdd-HHMMSS\n'
        printf '  [dry-run] append the %s stanza to /etc/network/interfaces\n' "$TRANSIT_BRIDGE"
        msg "  [dry-run] ifreload -s -a"
        msg "  [dry-run] ifreload -a"
    else
        BRIDGE_BACKUP="/etc/network/interfaces.bak-$(date +%Y%m%d-%H%M%S)"
        cp -a /etc/network/interfaces "$BRIDGE_BACKUP"
        printf '\n%s\n' "$BRIDGE_STANZA" >> /etc/network/interfaces
        BRIDGE_ADDED=true
        # Syntax check first: a broken edit would take the host network down on reload.
        ifreload -s -a
        ifreload -a
        ok "$TRANSIT_BRIDGE added (backup: $BRIDGE_BACKUP)"
    fi
fi

CURRENT_STEP="persisting the tun module"
TUN_CONF=/etc/modules-load.d/tun.conf
if $DRY_RUN; then
    printf '  [dry-run] write %s with tun\n' "$TUN_CONF"
    printf '  [dry-run] modprobe tun\n'
else
    if [ -e "$TUN_CONF" ]; then
        cp -a "$TUN_CONF" "$TUN_CONF.bak-$(date +%Y%m%d-%H%M%S)"
    fi
    install -d -m 0755 /etc/modules-load.d
    printf 'tun\n' > "$TUN_CONF"
    INSTALLED_HOST_FILES+=("$TUN_CONF")
    modprobe tun 2>/dev/null || true
fi

# ---------------------------------------------------------------- host: gateway/host files
CURRENT_STEP="host files and fstrim timer"
backup_if_exists() { # path
    local path=$1 backup
    if [ -e "$path" ]; then
        backup="$path.bak-$(date +%Y%m%d-%H%M%S)"
        cp -a "$path" "$backup"
        warn "backed up $path to $backup"
    fi
}

while IFS= read -r -d '' f; do
    rel=${f#"$REPO_DIR/gateway/host/"}
    # The fstrim units are generated below because their names and contents depend on the ids.
    case $rel in
        etc/systemd/system/gw-fstrim.service|etc/systemd/system/gw-fstrim.timer) continue ;;
    esac
    mode=$(stat -c '%a' "$f")
    if $DRY_RUN; then
        printf '  [dry-run] install -D -m %s %s /%s\n' "$mode" "${f#"$REPO_DIR/"}" "$rel"
    else
        backup_if_exists "/$rel"
        install -D -m "$mode" "$f" "/$rel"
        INSTALLED_HOST_FILES+=("/$rel")
    fi
done < <(find "$REPO_DIR/gateway/host" -type f -print0)

# Reuse the standard unit names only when an existing gw-fstrim.service already names these
# containers. Otherwise another deployment owns that name, so install uniquely named units.
FSTRIM_UNIT=gw-fstrim
if [ -e /etc/systemd/system/gw-fstrim.service ]; then
    if ! grep -qE "^ExecStart=.*pct fstrim ${CT_A}$" /etc/systemd/system/gw-fstrim.service ||
        ! grep -qE "^ExecStart=.*pct fstrim ${CT_B}$" /etc/systemd/system/gw-fstrim.service; then
        FSTRIM_UNIT="gw-fstrim-${CT_A}-${CT_B}"
        warn "existing gw-fstrim.service names other CTs; using ${FSTRIM_UNIT}.service and .timer"
    fi
fi
FSTRIM_SERVICE="/etc/systemd/system/${FSTRIM_UNIT}.service"
FSTRIM_TIMER="/etc/systemd/system/${FSTRIM_UNIT}.timer"
if $DRY_RUN; then
    printf '  [dry-run] write %s with CT ids %s and %s\n' "$FSTRIM_SERVICE" "$CT_A" "$CT_B"
    printf '  [dry-run] install -m 0644 %s %s\n' \
        "gateway/host/etc/systemd/system/gw-fstrim.timer" "$FSTRIM_TIMER"
else
    backup_if_exists "$FSTRIM_SERVICE"
    # Placeholders keep swapped ids (for example 311 and 310) from being substituted twice.
    sed -e "s/310/__GW_CT_A__/g" -e "s/311/__GW_CT_B__/g" \
        -e "s/__GW_CT_A__/${CT_A}/g" -e "s/__GW_CT_B__/${CT_B}/g" \
        "$REPO_DIR/gateway/host/etc/systemd/system/gw-fstrim.service" > "$FSTRIM_SERVICE"
    chmod 0644 "$FSTRIM_SERVICE"
    backup_if_exists "$FSTRIM_TIMER"
    install -m 0644 "$REPO_DIR/gateway/host/etc/systemd/system/gw-fstrim.timer" "$FSTRIM_TIMER"
    INSTALLED_HOST_FILES+=("$FSTRIM_SERVICE" "$FSTRIM_TIMER")
fi
run systemctl daemon-reload
run systemctl enable --now "${FSTRIM_UNIT}.timer"

# Resolve the template after the confirmation: pveam update and download change the host.
CURRENT_STEP="container template"
TEMPLATE=$(pveam list "$TPL_STORAGE" 2>/dev/null |
    awk '$1 ~ /debian-13-standard_.*_amd64\.tar\.(zst|gz)$/ { print $1 }' | sort | tail -n 1 || true)
if [ -z "$TEMPLATE" ]; then
    TEMPLATE_NAME=$(pveam available --section system 2>/dev/null |
        awk '$2 ~ /^debian-13-standard_.*_amd64\.tar\.(zst|gz)$/ { print $2 }' | sort | tail -n 1 || true)
    if [ -z "$TEMPLATE_NAME" ] && ! $DRY_RUN; then
        pveam update || die "pveam update failed"
        TEMPLATE_NAME=$(pveam available --section system 2>/dev/null |
            awk '$2 ~ /^debian-13-standard_.*_amd64\.tar\.(zst|gz)$/ { print $2 }' | sort | tail -n 1 || true)
    fi
    if $DRY_RUN && [ -z "$TEMPLATE_NAME" ]; then
        msg "  [dry-run] pveam update"
        TEMPLATE_NAME=debian-13-standard_<version>_amd64.tar.zst
    fi
    [ -n "$TEMPLATE_NAME" ] || die "no Debian 13 standard amd64 template is available"
    run pveam download "$TPL_STORAGE" "$TEMPLATE_NAME"
    TEMPLATE="$TPL_STORAGE:vztmpl/$TEMPLATE_NAME"
fi
# ---------------------------------------------------------------- containers
create_ct() { # id, hostname, startup order, nameserver, lan ip, transit ip
    local id=$1 host=$2 order=$3 ns=$4 lan=$5 transit=$6
    msg "Creating CT $id ($host)"
    run pct create "$id" "$TEMPLATE" \
        --hostname "$host" \
        --ostype debian \
        --arch amd64 \
        --unprivileged 1 \
        --features "nesting=1" \
        --dev0 /dev/net/tun \
        --cores 2 \
        --memory 1024 \
        --swap 0 \
        --rootfs "$STORAGE:8" \
        --onboot 1 \
        --startup "order=$order" \
        --timezone host \
        --nameserver "$ns" \
        --net0 "name=eth0,bridge=$LAN_BRIDGE,ip=$lan/24,gw=$GATEWAY" \
        --net1 "name=eth1,bridge=$TRANSIT_BRIDGE,ip=$transit/30" \
        --tags vpn-gateway
    run pct start "$id"
    wait_for_ct "$id"
}

CURRENT_STEP="container creation"
create_ct "$CT_A" vpn-a 3 10.99.0.2 "$IP_A" 10.99.0.1
create_ct "$CT_B" vpn-b 2 127.0.0.1 "$IP_B" 10.99.0.2

# The reference nameservers (AdGuard Home and B) are not usable until the manual Tailscale
# steps. Use LAN resolvers only while packages are downloaded, then restore the reference.
for ct in "$CT_A" "$CT_B"; do
    ct_sh "$ct" "printf 'nameserver %s\nnameserver 1.1.1.1\n' '$GATEWAY' > /etc/resolv.conf"
done

install_base() { # vmid
    local ct=$1
    msg "Installing base packages in CT $ct"
    ct_sh "$ct" "set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y -o Dpkg::Options::=--force-confold \\
    nftables curl ca-certificates ethtool unattended-upgrades"
    ct_write "$ct" 644 /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
    # Replacing the list after 50unattended-upgrades leaves only Debian security updates.
    ct_write "$ct" 644 /etc/apt/apt.conf.d/60gw-security-only.conf <<'EOF'
// Automatic installs are limited to security updates; feature updates stay manual.
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=${distro_codename},label=Debian-Security";
    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
};
EOF
}

CURRENT_STEP="base packages"
install_base "$CT_A"
install_base "$CT_B"
msg "Installing vpn-b extras (python3-minimal, apache2-utils)"
ct_sh "$CT_B" "set -e
export DEBIAN_FRONTEND=noninteractive
apt-get install -y -o Dpkg::Options::=--force-confold python3-minimal apache2-utils"

install_tailscale() { # vmid
    local ct=$1
    msg "Installing Tailscale in CT $ct"
    ct_sh "$ct" "set -e
export DEBIAN_FRONTEND=noninteractive
install -d -m 0755 /usr/share/keyrings
curl -fsSL '$TS_REPO_KEY' -o /usr/share/keyrings/tailscale-archive-keyring.gpg
printf '%s\n' '$TS_REPO_LINE' > /etc/apt/sources.list.d/tailscale.list
apt-get update
apt-get install -y -o Dpkg::Options::=--force-confold tailscale
[ -f /etc/default/tailscaled ] || : > /etc/default/tailscaled
if grep -q '^FLAGS=' /etc/default/tailscaled; then
    sed -i 's|^FLAGS=.*|FLAGS=\"--no-logs-no-support\"|' /etc/default/tailscaled
else
    printf '%s\n' 'FLAGS=\"--no-logs-no-support\"' >> /etc/default/tailscaled
fi"
}

CURRENT_STEP="Tailscale installation"
install_tailscale "$CT_A"
install_tailscale "$CT_B"

# ---------------------------------------------------------------- gateway files
CURRENT_STEP="gateway files"
msg "Copying gateway files into the containers"
push_tree "$CT_A" gateway/common
push_tree "$CT_A" gateway/ct-310-vpn-a
push_tree "$CT_B" gateway/common
push_tree "$CT_B" gateway/ct-311-vpn-b "opt/AdGuardHome/AdGuardHome.yaml.example"

# The repository file keeps its reference ADMIN_HOSTS set. The copy pushed into each container
# admits the Proxmox host's own LAN address plus every --admin-host address.
CURRENT_STEP="admin hosts in the pushed firewalls"
ADMIN_SET="{ $ADMIN_HOSTS_NFT }"
for ct in "$CT_A" "$CT_B"; do
    ct_sh "$ct" "set -e
sed -i 's|^define ADMIN_HOSTS = .*|define ADMIN_HOSTS = $ADMIN_SET|' /etc/nftables.conf
grep -qF 'define ADMIN_HOSTS = $ADMIN_SET' /etc/nftables.conf"
done
msg "Administration allowed from $ADMIN_HOSTS_NFT"

# gateway/common changes journald configuration, so the running journal must pick it up.
for ct in "$CT_A" "$CT_B"; do
    ct_sh "$ct" "systemctl restart systemd-journald"
done
# Apply only this project's file; sysctl --system would also apply unrelated system files.
for ct in "$CT_A" "$CT_B"; do
    ct_sh "$ct" "sysctl -p /etc/sysctl.d/60-gateway.conf >/dev/null"
done

# ---------------------------------------------------------------- AdGuard Home (vpn-b)
CURRENT_STEP="AdGuard Home"
msg "Installing AdGuard Home in CT $CT_B"
# Use the release checksum when one is published. When none can be verified, abort unless the
# operator passed --allow-unverified; the SHA-256 is printed either way.
read -r -d '' AGH_INSTALL <<'EOF' || true
set -e
url=https://static.adguard.com/adguardhome/release/AdGuardHome_linux_amd64.tar.gz
curl -fsSL "$url" -o /tmp/agh.tgz
expected=
for sums_url in \
    "${url}.sha256" \
    'https://static.adguard.com/adguardhome/release/checksums.txt' \
    'https://github.com/AdguardTeam/AdGuardHome/releases/latest/download/checksums.txt'; do
    if ! curl -fsSL "$sums_url" -o /tmp/agh.sums 2>/dev/null; then
        continue
    fi
    if grep -q 'AdGuardHome_linux_amd64.tar.gz' /tmp/agh.sums; then
        expected=$(awk '/AdGuardHome_linux_amd64[.]tar[.]gz[[:space:]]*$/ {print $1}' /tmp/agh.sums | head -n 1)
    else
        expected=$(awk '{print $1}' /tmp/agh.sums | head -n 1)
    fi
    case "$expected" in
        *[!0-9a-fA-F]*|'') expected= ;;
    esac
    if [ "${#expected}" -eq 64 ]; then
        break
    fi
    expected=
done
actual=$(sha256sum /tmp/agh.tgz | awk '{print $1}')
if [ -n "$expected" ]; then
    if [ "$expected" != "$actual" ]; then
        printf 'AdGuard Home checksum mismatch\n' >&2
        exit 1
    fi
    printf 'AdGuard Home checksum verified\n'
else
    printf 'AdGuard Home SHA-256: %s\n' "$actual"
    if [ "$AGH_ALLOW_UNVERIFIED" = true ]; then
        printf 'No published checksum could be verified; continuing because --allow-unverified was given.\n'
    else
        printf 'No published checksum could be verified; aborting. Re-run with --allow-unverified to install anyway, or compare the SHA-256 above with the release page.\n' >&2
        exit 1
    fi
fi
rm -rf /tmp/AdGuardHome
tar -xzf /tmp/agh.tgz -C /tmp
install -d -m 0755 /opt/AdGuardHome
install -m 0755 /tmp/AdGuardHome/AdGuardHome /opt/AdGuardHome/AdGuardHome
rm -rf /tmp/AdGuardHome /tmp/agh.tgz /tmp/agh.sums
EOF
# The heredoc is quoted, so pass the host-side decision in as a leading assignment.
ct_sh "$CT_B" "AGH_ALLOW_UNVERIFIED=$ALLOW_UNVERIFIED
$AGH_INSTALL"

# The example config is installed only on first run. The random admin password is generated
# inside vpn-b, used to build a bcrypt hash, and stored at /root/adguard-admin.txt (mode 600).
read -r -d '' AGH_INIT <<'EOF' || true
set -e
pass=$(head -c 32 /dev/urandom | base64 | tr -d '\n')
hash=$(printf '%s\n' "$pass" | htpasswd -inBC 10 admin | cut -d: -f2)
printf '%s\n' "$pass" > /root/adguard-admin.txt
chmod 600 /root/adguard-admin.txt
sed "s|REPLACE_WITH_BCRYPT_HASH|$hash|" /root/AdGuardHome.yaml.example > /opt/AdGuardHome/AdGuardHome.yaml
chmod 600 /opt/AdGuardHome/AdGuardHome.yaml
rm -f /root/AdGuardHome.yaml.example
EOF

if $DRY_RUN; then
    printf '  [dry-run] pct push %s %s /root/AdGuardHome.yaml.example --perms 600\n' \
        "$CT_B" "$A_AGH_EXAMPLE"
    ct_sh "$CT_B" "$AGH_INIT"
elif pct exec "$CT_B" -- test -e /opt/AdGuardHome/AdGuardHome.yaml; then
    ok "AdGuardHome.yaml already exists in CT $CT_B; keeping its admin password"
else
    pct push "$CT_B" "$REPO_DIR/$A_AGH_EXAMPLE" /root/AdGuardHome.yaml.example --perms 600
    ct_sh "$CT_B" "$AGH_INIT"
    ok "AdGuardHome.yaml created; password in /root/adguard-admin.txt (mode 600)"
fi

ct_sh "$CT_B" "/opt/AdGuardHome/AdGuardHome -s install"

# ---------------------------------------------------------------- services
CURRENT_STEP="services"
msg "Enabling services in CT $CT_B"
ct_sh "$CT_B" "set -e
systemctl daemon-reload
systemctl enable tailscaled nftables udp-gro-forwarding AdGuardHome gw-exitwatch
systemctl start udp-gro-forwarding || true
systemctl restart tailscaled
systemctl start AdGuardHome
systemctl start nftables"
warn "gw-exitwatch is enabled but not started: it needs a working Tailscale login first"

msg "Enabling services in CT $CT_A"
ct_sh "$CT_A" "set -e
systemctl daemon-reload
systemctl enable tailscaled udp-gro-forwarding gw-routing gw-shaping nftables
systemctl start udp-gro-forwarding || true
systemctl start gw-routing
systemctl restart tailscaled
systemctl start nftables
systemctl start gw-shaping || printf '%s\n' 'gw-shaping needs tailscale0, which appears after tailscale up; start it later with systemctl start gw-shaping' >&2"
warn "gw-shaping needs tailscale0; if it did not start, run systemctl start gw-shaping after the login"

# Restore the reference resolvers. They only work after the manual Tailscale and DNS steps.
CURRENT_STEP="resolver restore"
ct_sh "$CT_A" "printf 'nameserver 10.99.0.2\n' > /etc/resolv.conf"
ct_sh "$CT_B" "printf 'nameserver 127.0.0.1\n' > /etc/resolv.conf"

# ---------------------------------------------------------------- manual steps
CURRENT_STEP="final output"
ok "Gateway installed. Nothing was logged in to Tailscale and no auth key was used."
cat <<EOF

Manual steps, in order:
  1. Log in vpn-b, enable the Mullvad add-on in the Tailscale admin console, then select a node:
       pct exec $CT_B -- /usr/local/sbin/gw-first-login
       pct exec $CT_B -- tailscale set --exit-node=pt-lis-wg-201.mullvad.ts.net --exit-node-allow-lan-access=true
       pct exec $CT_B -- systemctl restart gw-exitwatch
     The firewall has no DNS path before the tunnel exists. gw-first-login inserts a temporary
     rule at the top of vpn-b's inet gw output chain allowing UDP and TCP port 53 to the LAN
     gateway only, runs tailscale up with the arguments you pass, and restores the ruleset
     (systemctl restart nftables) on exit. Set GW_LAN_GATEWAY if the default route is not the
     LAN gateway.
  2. Log in vpn-a and approve it as an exit node in the admin console:
       pct exec $CT_A -- tailscale up --advertise-exit-node
  3. In Tailnet DNS, add vpn-b's Tailscale address as a nameserver with "Use with exit node":
       pct exec $CT_B -- tailscale ip -4
  4. On each client, choose vpn-a as the exit node, then check for leaks from the checkout:
       bash tests/test18-leak-sweep.sh
  AdGuard Home admin: http://$IP_B:3000, user admin. It answers only from ADMIN_HOSTS
  in vpn-b's /etc/nftables.conf ($ADMIN_HOSTS_NFT; the host LAN address plus --admin-host).
  Add more with --admin-host and a re-run, or edit that set. Password (never printed here):
       pct exec $CT_B -- cat /root/adguard-admin.txt
EOF
