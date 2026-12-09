# Install on Proxmox VE

`install/install.sh` builds the reference gateway from this repository on a Proxmox VE 9 host:
the empty transit bridge, both Debian 13 containers, every package, every file under `gateway/`,
and the systemd services. It follows the community helper script style: one command, a plan,
a confirmation, and a numbered list of manual steps at the end.

It does **not** log in to Tailscale, enable the Mullvad add-on, change tailnet DNS, or choose an
exit node on a client. Those need the Tailscale admin console and are listed below.

## Requirements

- Proxmox VE 9, root on the host.
- A checkout of this repository on the host.
- An active storage with `vztmpl` content for the Debian 13 template (detected automatically,
  usually `local`) and an active storage for the 8 GiB root filesystems (`--storage`, default
  `local-lvm`). The script validates both with `pvesm status`.
- Two free IPv4 addresses on the LAN and container ids that are free among all LXC and VM
  guests (the script checks `/etc/pve/.vmlist`).
- The host can reach the internet to download the template, packages, Tailscale and AdGuard Home.
- 16 GiB of logical rootfs space (thin volumes allocate on use) and a few minutes of time.

The reference values assume a `192.168.1.0/24` LAN, VLAN-free `vmbr0`, and a router at
`192.168.1.1`. The script refuses addresses outside `192.168.1.0/24` unless
`--force-network` is given. `gateway/ct-310-vpn-a/usr/local/sbin/gw-routing`, both
`etc/nftables.conf` files and the `ADMIN_HOSTS` set (default `192.168.1.176` and
`192.168.1.200`) assume that network, so edit them before using `--force-network`.

## Quick start

```bash
git clone https://github.com/Cabacadosinformaticos/failclosed-gateway.git
sudo bash failclosed-gateway/install/install.sh
```

Or as one line:

```bash
git clone https://github.com/Cabacadosinformaticos/failclosed-gateway.git && sudo bash failclosed-gateway/install/install.sh
```

Preview without changing anything:

```bash
sudo bash install/install.sh --dry-run
```

Unattended run with the reference values:

```bash
sudo bash install/install.sh --yes
```

The script is meant to be run from the checkout, not copied to another directory.

## Options

| Option | Default | Meaning |
|---|---|---|
| `--ct-a ID` | `310` | vpn-a container id |
| `--ct-b ID` | `311` | vpn-b container id |
| `--ip-a ADDR` | `192.168.1.24` | vpn-a address on the LAN bridge |
| `--ip-b ADDR` | `192.168.1.25` | vpn-b address on the LAN bridge |
| `--gateway ADDR` | `192.168.1.1` | LAN gateway for both containers |
| `--lan-bridge NAME` | `vmbr0` | existing LAN bridge |
| `--transit-bridge NAME` | `vmbr9` | empty bridge created between the containers |
| `--storage NAME` | `local-lvm` | rootfs storage |
| `--force-network` | off | allow addresses outside `192.168.1.0/24` (edit `gateway/` first) |
| `--yes` | off | no confirmation prompts |
| `--dry-run` | off | print every command, change nothing |
| `-h`, `--help` | | usage |

The LAN prefix is fixed at `/24` and the transit addresses stay `10.99.0.1/30` and
`10.99.0.2/30`, matching the firewall, routing and AdGuard files in `gateway/`.

`--dry-run` still runs the read-only probes (`id`, `pveversion`, `ping`, `pvesm`, `pveam`) so
the preflight report matches a real run, but it changes nothing.

## What the script does

1. Refuses to run unless it is root on a Proxmox host, both container ids are free among LXC
   and VM guests, the chosen storages are active, and both LAN addresses are free (a ping
   reply or an existing container using the address counts as in use).
2. Prints the plan and asks for confirmation. `--yes` skips the question. `--dry-run` runs
   only read-only probes and prints commands.
3. Adds the empty transit bridge to `/etc/network/interfaces` (or finds it in
   `/etc/network/interfaces.d/`), after backing up the file, showing the stanza, asking again,
   and syntax checking with `ifreload -s -a` before `ifreload -a`. A bridge already used by a
   guest is refused; pass a free `--transit-bridge`.
4. Installs `gateway/host/**` on the host, backing up overwritten files, and enables the fstrim
   timer. The units keep the `gw-fstrim` name, or become `gw-fstrim-<A>-<B>` when another
   `gw-fstrim.service` with different ids already exists.
5. Finds or downloads `debian-13-standard_*_amd64.tar.zst` on a template storage. An existing
   template is reused.
6. Creates both containers as unprivileged Debian 13 with `nesting=1`, `/dev/net/tun`,
   2 cores, 1024 MiB RAM, 0 swap, an 8 GiB rootfs, `onboot=1`, startup order 3 (vpn-a) and
   2 (vpn-b), host timezone, and the reference network layout and tags.
7. Installs `nftables`, `curl`, `ca-certificates`, `ethtool`, `unattended-upgrades` (security
   updates only) and Tailscale from the official Debian trixie repository in both containers.
   vpn-b also gets `python3-minimal`, `apache2-utils` and AdGuard Home in `/opt/AdGuardHome`.
8. Copies `gateway/common/**` and the container specific trees with `pct push`, keeping
   `/usr/local/sbin/*` executable, then restarts `systemd-journald` so the copied journald
   drop-in takes effect.
9. Creates `/opt/AdGuardHome/AdGuardHome.yaml` from the example only if it does not exist. The
   `REPLACE_WITH_BCRYPT_HASH` placeholder becomes a bcrypt hash of a random password, and the
   password is written to `/root/adguard-admin.txt` (mode 600) inside vpn-b. It is never
   printed by the script. The AdGuard Home tarball is verified when the release publishes a
   checksum; otherwise its SHA-256 is printed for comparison.
10. Applies only `/etc/sysctl.d/60-gateway.conf`, installs the AdGuard Home service, and
    enables `nftables` and `udp-gro-forwarding` in both containers, `gw-routing` and
    `gw-shaping` on vpn-a, `AdGuardHome` and `gw-exitwatch` on vpn-b, and the fstrim timer on
    the host. `gw-shaping` needs `tailscale0`, so a failed start is a warning to retry after
    the Tailscale login.
11. Restores the reference nameservers and prints the manual steps.

During package installation the containers use the LAN gateway and `1.1.1.1` as temporary
resolvers, because AdGuard Home and the tunnel are not usable yet. The reference nameservers
are restored before the script ends.

`gw-exitwatch` is enabled but not started. It moves vpn-b between Mullvad exit nodes and is
only useful after Tailscale is logged in and a Mullvad exit node exists. Starting it earlier
would only log failures every ten seconds.

## Manual steps

The script ends by printing these with the real container ids. They cannot be automated because
they use the Tailscale admin console and a Mullvad account.

1. Log in vpn-b, enable the Mullvad add-on for it in the Tailscale admin console, then select an
   exit node and start the watcher:

   ```bash
   pct exec 311 -- tailscale up
   # in the admin console: enable the Mullvad add-on for vpn-b
   pct exec 311 -- tailscale set --exit-node=pt-lis-wg-201.mullvad.ts.net --exit-node-allow-lan-access=true
   pct exec 311 -- systemctl restart gw-exitwatch
   ```

2. Log in vpn-a and approve it as an exit node in the admin console:

   ```bash
   pct exec 310 -- tailscale up --advertise-exit-node
   # in the admin console: approve the exit node
   ```

3. In **Tailnet DNS**, add vpn-b's Tailscale address as a nameserver and tick
   **Use with exit node**. Find the address with:

   ```bash
   pct exec 311 -- tailscale ip -4
   ```

4. On each client, select vpn-a as the exit node. From the test machine run:

   ```bash
   bash tests/test18-leak-sweep.sh
   ```

### First login and the kill switch

The first `tailscale up` on vpn-b may need DNS outside the tunnel. The vpn-b firewall only lets
marked Tailscale transport, replies over the transit link and administration leave the container,
so the control plane hostname cannot be resolved through AdGuard Home before an exit node exists.
If the login hangs, delete the gateway tables on vpn-b, complete the login and the Mullvad add-on
steps, then load the firewall again:

```bash
pct exec 311 -- nft delete table inet gw
pct exec 311 -- nft delete table ip gw_nat
pct exec 311 -- tailscale up
# enable the Mullvad add-on and select the exit node
pct exec 311 -- systemctl restart nftables
```

Stopping `nftables.service` is not enough: the Debian unit has no `ExecStop`, so the rules stay
loaded. Deleting the two tables removes only this project's rules, not the tables Tailscale
creates. `nftables` stays enabled, so the fail-closed behaviour returns after the next boot in
any case.

## AdGuard Home

The admin interface is `http://<vpn-b LAN address>:3000`, user `admin`. The random password is
inside vpn-b and is never printed during installation:

```bash
pct exec 311 -- cat /root/adguard-admin.txt
```

The admin API on port 3000 answers only from the `ADMIN_HOSTS` set in vpn-b's
`/etc/nftables.conf` (repository copy: `gateway/ct-311-vpn-b/etc/nftables.conf`), by default
`192.168.1.176` and `192.168.1.200`. Add your workstation to that set inside vpn-b, then run
`pct exec 311 -- systemctl restart nftables`.

The installer verifies the AdGuard Home tarball against the release checksum file when one is
published (`.sha256` next to the tarball, otherwise `checksums.txt`). If neither exists, it
prints the tarball's SHA-256 so you can compare it with the release page.

## Re-running and idempotency

- An existing transit bridge stanza (in `/etc/network/interfaces` or `interfaces.d`) and an
  existing Debian 13 template are reused. The bridge is reused only when no LXC or VM uses it.
- Host files are backed up before they are overwritten. An existing `gw-fstrim.service` with
  other ids triggers `gw-fstrim-<A>-<B>.service` and `.timer` instead of an overwrite.
- The script refuses to continue if either container id already exists as an LXC or VM, or if
  an address is already present in a container config. Remove the containers first to rebuild
  them; the error trap prints the cleanup commands.

## Notes and limits

- No Tailscale auth key or other secret is stored in the script or the repository.
- An amd64 host is assumed: the template selection and the AdGuard Home download are amd64 only.
- Root passwords for the containers are not set. Use `pct enter <id>` from the host.
- The fstrim units are generated with the chosen CT ids. If `gw-fstrim.service` already
  belongs to another deployment, the script installs `gw-fstrim-<A>-<B>.service` and `.timer`.
- `tests/test18-leak-sweep.sh` and the other tests hardcode the reference host, SSH key and MAC
  addresses. They are written for the reference deployment, not for a generic one.
- The containers use the host timezone; there is no separate timezone option.
