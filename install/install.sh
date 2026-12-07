#!/usr/bin/env bash
# Build the whole gateway on a Proxmox VE 9 host: transit bridge, containers, packages,
# gateway/ files and services. No Tailscale login, no auth keys, no printed AdGuard password.
set -euo pipefail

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

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEMPLATE=""
A_AGH_EXAMPLE="gateway/ct-311-vpn-b/opt/AdGuardHome/AdGuardHome.yaml.example"
TS_REPO_KEY=https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg
TS_REPO_LINE='deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian trixie main'
AGH_URL=https://static.adguard.com/adguardhome/release/AdGuardHome_linux_amd64.tar.gz
# ---------------------------------------------------------------- output
msg() { printf '%s\n' "$*"; }
ok() { printf '[ok] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*"; }
die() { printf '[error] %s\n' "$*" >&2; exit 1; }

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
  --yes                do not ask for confirmation
  --dry-run            print every command and change nothing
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
[ "$(id -u)" -eq 0 ] || die "run as root on the Proxmox VE host"
command -v pveversion >/dev/null 2>&1 || die "pveversion not found: this is not a Proxmox VE host"
pveversion >/dev/null 2>&1 || die "pveversion failed: this is not a Proxmox VE host"

[[ $CT_A =~ ^[0-9]+$ ]] && [ "$CT_A" -ge 100 ] || die "--ct-a must be a container id of 100 or more"
[[ $CT_B =~ ^[0-9]+$ ]] && [ "$CT_B" -ge 100 ] || die "--ct-b must be a container id of 100 or more"
[ "$CT_A" != "$CT_B" ] || die "--ct-a and --ct-b must differ"
for ip in "$IP_A" "$IP_B" "$GATEWAY"; do
    ipv4_valid "$ip" || die "not a valid IPv4 address: $ip"
done
[ "$IP_A" != "$IP_B" ] || die "--ip-a and --ip-b must differ"
[ "$LAN_BRIDGE" != "$TRANSIT_BRIDGE" ] || die "the LAN and transit bridges must differ"
ip link show "$LAN_BRIDGE" >/dev/null 2>&1 || die "LAN bridge $LAN_BRIDGE does not exist"

[ -d "$REPO_DIR/gateway" ] || die "run this script from a repository checkout (gateway/ not found)"
for d in gateway/common gateway/ct-310-vpn-a gateway/ct-311-vpn-b gateway/host; do
    [ -d "$REPO_DIR/$d" ] || die "missing directory in checkout: $d"
done

for ct in "$CT_A" "$CT_B"; do
    if [ -e "/etc/pve/lxc/$ct.conf" ]; then
        die "CT $ct already exists; remove it first or choose other ids"
    fi
done

if command -v ping >/dev/null 2>&1; then
    for ip in "$IP_A" "$IP_B"; do
        if ping -c 1 -W 1 "$ip" >/dev/null 2>&1; then
            die "IP $ip answers ping; choose a free address with --ip-a/--ip-b"
        fi
    done
else
    warn "ping not found; skipping the address-in-use check"
fi

# Template storages hold vztmpl content and are often not the rootfs storage.
TPL_STORAGE=$(pvesm status --content vztmpl 2>/dev/null | awk 'NR > 1 { print $1; exit }' || true)
[ -n "$TPL_STORAGE" ] || TPL_STORAGE=local

# ---------------------------------------------------------------- plan
msg "=== Plan ========================================================"
msg "  vpn-a  CT $CT_A  ${IP_A}/24 gw $GATEWAY, transit 10.99.0.1/30 on $TRANSIT_BRIDGE"
msg "  vpn-b  CT $CT_B  ${IP_B}/24 gw $GATEWAY, transit 10.99.0.2/30 on $TRANSIT_BRIDGE"
msg "  Debian 13 standard amd64 template from $TPL_STORAGE (downloaded if missing), rootfs $STORAGE:8G"
msg "  unprivileged, nesting=1, /dev/net/tun, nameservers 10.99.0.2 and 127.0.0.1"
msg "  vpn-a services nftables, udp-gro-forwarding, gw-routing, gw-shaping"
msg "  vpn-b services nftables, AdGuardHome, gw-exitwatch (enabled, not started)"
msg "  host $TRANSIT_BRIDGE bridge stanza, gateway/host files, gw-fstrim.timer"
msg "  packages nftables, curl, ca-certificates, ethtool, unattended-upgrades, tailscale,"
msg "           plus python3-minimal, apache2-utils and AdGuard Home on vpn-b"
msg "=================================================================="

confirm "Create the containers and install the gateway?" || die "aborted by the user"
$DRY_RUN && warn "dry run: no host, container or network change will be made"
# ---------------------------------------------------------------- host: transit bridge
BRIDGE_STANZA=$(printf 'auto %s\niface %s inet manual\n\tbridge-ports none\n\tbridge-stp off\n\tbridge-fd 0' \
    "$TRANSIT_BRIDGE" "$TRANSIT_BRIDGE")

if grep -qE "^iface[[:space:]]+${TRANSIT_BRIDGE}[[:space:]]" /etc/network/interfaces 2>/dev/null; then
    ok "$TRANSIT_BRIDGE is already configured in /etc/network/interfaces"
else
    msg "Host networking change, to be appended to /etc/network/interfaces:"
    printf '%s\n' "$BRIDGE_STANZA" | sed 's/^/  /'
    confirm "Add $TRANSIT_BRIDGE and reload host networking?" ||
        die "aborted by the user at the bridge step"
    if $DRY_RUN; then
        printf '  [dry-run] append the %s stanza to /etc/network/interfaces\n' "$TRANSIT_BRIDGE"
        msg "  [dry-run] ifreload -a"
    else
        printf '\n%s\n' "$BRIDGE_STANZA" >> /etc/network/interfaces
        ifreload -a
        ok "$TRANSIT_BRIDGE added"
    fi
fi

run sh -c 'modprobe tun 2>/dev/null || true'

# ---------------------------------------------------------------- host: gateway/host files
while IFS= read -r -d '' f; do
    rel=${f#"$REPO_DIR/gateway/host/"}
    mode=$(stat -c '%a' "$f")
    if $DRY_RUN; then
        printf '  [dry-run] install -D -m %s %s /%s\n' "$mode" "${f#"$REPO_DIR/"}" "$rel"
    else
        install -D -m "$mode" "$f" "/$rel"
    fi
done < <(find "$REPO_DIR/gateway/host" -type f -print0)

run systemctl daemon-reload
run systemctl enable --now gw-fstrim.timer
if [ "$CT_A" != 310 ] || [ "$CT_B" != 311 ]; then
    warn "gw-fstrim.service names CTs 310 and 311; edit /etc/systemd/system/gw-fstrim.service"
fi

# Resolve the template after the confirmation: pveam update and download change the host.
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

install_tailscale "$CT_A"
install_tailscale "$CT_B"

# ---------------------------------------------------------------- gateway files
msg "Copying gateway files into the containers"
push_tree "$CT_A" gateway/common
push_tree "$CT_A" gateway/ct-310-vpn-a
push_tree "$CT_B" gateway/common
push_tree "$CT_B" gateway/ct-311-vpn-b "opt/AdGuardHome/AdGuardHome.yaml.example"

for ct in "$CT_A" "$CT_B"; do
    ct_sh "$ct" "sysctl --system >/dev/null"
done

# ---------------------------------------------------------------- AdGuard Home (vpn-b)
msg "Installing AdGuard Home in CT $CT_B"
ct_sh "$CT_B" "set -e
curl -fsSL '$AGH_URL' -o /tmp/agh.tgz
rm -rf /tmp/AdGuardHome
tar -xzf /tmp/agh.tgz -C /tmp
install -d -m 0755 /opt/AdGuardHome
install -m 0755 /tmp/AdGuardHome/AdGuardHome /opt/AdGuardHome/AdGuardHome
rm -rf /tmp/AdGuardHome /tmp/agh.tgz"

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
msg "Enabling services in CT $CT_B"
ct_sh "$CT_B" "set -e
systemctl daemon-reload
systemctl enable tailscaled nftables AdGuardHome gw-exitwatch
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
systemctl start gw-shaping"

# Restore the reference resolvers. They only work after the manual Tailscale and DNS steps.
ct_sh "$CT_A" "printf 'nameserver 10.99.0.2\n' > /etc/resolv.conf"
ct_sh "$CT_B" "printf 'nameserver 127.0.0.1\n' > /etc/resolv.conf"

# ---------------------------------------------------------------- manual steps
ok "Gateway installed. Nothing was logged in to Tailscale and no auth key was used."
cat <<EOF

Manual steps, in order:
  1. Log in vpn-b, enable the Mullvad add-on in the Tailscale admin console, then select a node:
       pct exec $CT_B -- tailscale up
       pct exec $CT_B -- tailscale set --exit-node=pt-lis-wg-201.mullvad.ts.net --exit-node-allow-lan-access=true
       pct exec $CT_B -- systemctl restart gw-exitwatch
     If the first login cannot resolve DNS, in vpn-b: nft delete table inet gw; nft delete table ip gw_nat;
     log in, then: systemctl restart nftables
  2. Log in vpn-a and approve it as an exit node in the admin console:
       pct exec $CT_A -- tailscale up --advertise-exit-node
  3. In Tailnet DNS, add vpn-b's Tailscale address as a nameserver with "Use with exit node":
       pct exec $CT_B -- tailscale ip -4
  4. On each client, choose vpn-a as the exit node, then check for leaks from the checkout:
       bash tests/test18-leak-sweep.sh
  AdGuard Home admin: http://$IP_B:3000, user admin. Password (never printed here):
       pct exec $CT_B -- cat /root/adguard-admin.txt
EOF
