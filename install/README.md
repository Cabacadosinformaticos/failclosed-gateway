# Install on Proxmox VE

`install/install.sh` builds the reference gateway from this repository on a Proxmox VE 9 host:
the empty transit bridge, both Debian 13 containers, every package, every file under `gateway/`,
and the systemd services. It follows the community helper script style: one command, a plan,
a confirmation, and a numbered list of manual steps at the end. It also asks which provider
vpn-b exits through (the tested Tailscale Mullvad add-on by default, or an experimental
WireGuard tunnel to Mullvad, Proton VPN or another provider) and which DoH block list vpn-a
uses (a curated static list by default, or that list plus HaGeZi's refreshed download).

It does **not** log in to Tailscale, enable the Mullvad add-on, change tailnet DNS, or choose an
exit node on a client. Those need the Tailscale admin console and are listed below.

## Requirements

- Proxmox VE 9, root on the host.
- `curl` and `tar` for the one-line install, or a checkout of this repository on the host.
- An active storage with `vztmpl` content for the Debian 13 template (detected automatically,
  usually `local`) and an active storage for the 8 GiB root filesystems (`--storage`, default
  `local-lvm`). The script validates both with `pvesm status`.
- Two free IPv4 addresses on the LAN and container ids that are free among all LXC and VM
  guests (the script checks `/etc/pve/.vmlist`).
- The host can reach the internet to download the template, packages, Tailscale and AdGuard Home.
- 16 GiB of logical rootfs space (thin volumes allocate on use) and a few minutes of time.
- For a WireGuard provider, an account there and one WireGuard configuration file for a single
  server, copied to the host.

The reference values assume a `192.168.1.0/24` LAN, VLAN-free `vmbr0`, and a router at
`192.168.1.1`. The script refuses addresses outside `192.168.1.0/24` unless
`--force-network` is given. `gateway/ct-310-vpn-a/usr/local/sbin/gw-routing` and both
`etc/nftables.conf` files assume that network, so edit them before using `--force-network`.
The pushed `ADMIN_HOSTS` set is generated from the host's own LAN address and `--admin-host`,
so it follows the chosen LAN automatically.

## Quick start

One line, like the Proxmox community scripts. It downloads the repository tarball at the latest
release tag (or `main` when there is no release) into a temporary directory and runs the
installer from there:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Cabacadosinformaticos/failclosed-gateway/main/install/bootstrap.sh)"
```

Preview the same one line without changing anything (add `sudo` for the read-only host probes):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Cabacadosinformaticos/failclosed-gateway/main/install/bootstrap.sh)" _ --dry-run
```

Set `GW_REF` to install another tag or branch:

```bash
GW_REF=v1.2.0 bash -c "$(curl -fsSL https://raw.githubusercontent.com/Cabacadosinformaticos/failclosed-gateway/main/install/bootstrap.sh)"
```

Or clone the repository and run the installer from the checkout:

```bash
git clone https://github.com/Cabacadosinformaticos/failclosed-gateway.git
sudo bash failclosed-gateway/install/install.sh
```

Unattended run with the reference values: add `--yes` to any of the commands above.

The bootstrap needs only `curl` and `tar`. The temp directory is removed on success; when the
install fails it is kept and printed so the logs and files can be inspected.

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
| `--admin-host IP` | host LAN address | also allow administration from `IP`; repeatable |
| `--provider KEY` | `tailscale-mullvad` | vpn-b exit: `tailscale-mullvad`, `mullvad`, `proton` or `wireguard` |
| `--doh-list MODE` | `static` | vpn-a DoH block list: `static` (curated) or `hagezi` (curated plus the daily download) |
| `--filters PROFILE` | `normal` | AdGuard Home block lists on vpn-b: `none`, `minimal`, `normal`, `heavy` or `extreme` |
| `--upstream NAME` | `quad9` | upstream DNS servers for AdGuard Home; the full list is below |
| `--wg-config PATH` | none | WireGuard configuration file on the host; required for the WireGuard providers with `--yes` |
| `--check-wg-config PATH` | none | validate `PATH` and print the normalised configuration with the PrivateKey hidden, then exit |
| `--allow-unverified` | off | install AdGuard Home even when no release checksum can be verified |
| `--force-network` | off | allow addresses outside `192.168.1.0/24` (edit `gateway/` first) |
| `--yes` | off | no confirmation prompts |
| `--dry-run` | off | print every command, change nothing (no root or `pveversion` needed) |
| `-h`, `--help` | | usage |

The LAN prefix is fixed at `/24` and the transit addresses stay `10.99.0.1/30` and
`10.99.0.2/30`, matching the firewall, routing and AdGuard files in `gateway/`.

The `ADMIN_HOSTS` set in both pushed `/etc/nftables.conf` files is rewritten for this host: it
always contains the first IPv4 address of the LAN bridge, plus every `--admin-host` address.
The repository files keep the reference set.

`--dry-run` still runs the read-only probes (`ping`, `pvesm`, `pveam`, `ip`) so the preflight
report matches a real run, but it changes nothing. It skips the root and `pveversion` checks,
so it also works off a Proxmox host. Add `--allow-unverified` to preview an unsigned AdGuard
Home install.

## VPN provider menu

Without `--provider`, the script asks on a terminal: a `whiptail` menu when it is installed,
otherwise a numbered prompt. With `--yes`, or when stdin is not a terminal, it uses the default.

| Key | Menu entry | Backend |
|---|---|---|
| `tailscale-mullvad` | Tailscale Mullvad add-on (default, tested) | the setup described in the rest of this page |
| `mullvad` | Mullvad, own account (WireGuard file) | `wg-quick` |
| `proton` | Proton VPN (WireGuard file) | `wg-quick` |
| `wireguard` | Other WireGuard provider (file) | `wg-quick` |

For `mullvad`, `proton` and `wireguard` the script prints short steps to get one Linux
WireGuard configuration file from the provider's account page, asks for the file path on the
host (or uses `--wg-config`), and validates the file before changing anything. Exactly one
`[Interface]` must have `PrivateKey` and an IPv4 `Address`, and exactly one `[Peer]` must have
`PublicKey`, `Endpoint` and an `AllowedIPs` entry for `0.0.0.0/0`. The `Endpoint` must be
`IPv4:port`; a host name is refused because resolving it would need a path before the tunnel
exists. Lines `Table`, `FwMark`, `PreUp`, `PostUp`, `PreDown`, `PostDown` and `SaveConfig` are
refused: they would run commands as root in vpn-b or move the tunnel's routes away from the layout
the firewall and the CI test assume. Error messages name the field, never the private key.

The validated file is normalised into `/etc/wireguard/wg0.conf` inside vpn-b with mode 600.
`DNS` lines are dropped because vpn-b resolves through AdGuard Home, and IPv6 entries in
`Address` and `AllowedIPs` are dropped because the gateway is IPv4 only. The private key never
lands in a temporary file on the host and is never printed. `--check-wg-config PATH` runs the
same validation and normalisation alone and prints the result with the PrivateKey hidden.

WireGuard providers are experimental: the firewall is tested in CI, the full install was not run
against a live provider.

## DoH block list

Without `--doh-list`, the script asks on a terminal after the provider question, with the same
`whiptail` or numbered-prompt pattern. With `--yes`, or when stdin is not a terminal, it uses
the default.

| Mode | What vpn-a blocks |
|---|---|
| `static` | the curated list of 56 resolver addresses in the `doh-static` block of vpn-a's `/etc/nftables.conf` |
| `hagezi` | that curated list plus HaGeZi's DoH IP list (about 1 500 addresses), refreshed daily |

The choice is written as `DOH_MODE=` in `/etc/gw/doh.conf` inside vpn-a. `DOH_URL`, `DOH_MIN`
(500) and `DOH_MAX` (20000) in the same file control the download. `gw-sets update-doh`
validates every IPv4 entry, refuses private and special-use ranges, and keeps the previous set
when the download fails or carries too few or too many valid entries. Entries listed in
`/etc/gw/doh-allow.txt` are removed from the download only; the file cannot punch a hole in a
static block such as `45.90.28.0/24`.

`gw-doh-update.timer` refreshes the hagezi download at boot and daily; the static list is always
present. `gw-ts-update.timer` runs hourly on both containers and refreshes the Tailscale control,
login and log addresses plus the DERP relays reported by `tailscale debug derp-map`. Both helpers
write one journal line per set with the static and dynamic entry counts and the result.

## Block lists and upstream DNS

Without `--filters` and `--upstream`, the script asks on a terminal after the DoH question: a
scrollable screen lists every profile with what it contains and its risks (arrow keys scroll,
Tab then Enter continues), then two menus. With `--yes`, or when stdin is not a terminal, it uses
`normal` and `quad9`. Both menus are built from `gw-dns-profile`, the helper that vpn-b also runs,
so the installer and the gateway never disagree on what a name means.

| Profile | Lists | Risk | vpn-b memory |
|---|---|---|---|
| `none` | HaGeZi DoH only | nothing breaks; no ad, tracker or threat blocking | 1024 MB |
| `minimal` | HaGeZi Light, Threat Intelligence mini, DoH only | very low breakage, fewer trackers and threats blocked | 1024 MB |
| `normal` (default) | HaGeZi Pro, AdGuard DNS filter, Threat Intelligence medium, DoH only, the gateway's own list | low: an odd tracking link or app analytics screen | 1024 MB |
| `heavy` | normal with Threat Intelligence full, plus AdGuard phishing list, Phishing Army, URLhaus, HaGeZi native Windows and Office, HaGeZi DynDNS | Windows activity history and some Office diagnostics stop; DuckDNS, No-IP and similar names stop resolving; a rare legitimate site listed after a compromise | 1536 MB |
| `extreme` | heavy with HaGeZi Pro++ instead of Pro, plus Badware Hoster and Most Abused TLDs | high: Google Tag Manager, some shopping and affiliate links, free hosting sites such as blogspot.com and whole top-level domains (`.biz`, `.club`, `.shop`, `.top` and about 440 more) | 1536 MB |

The DoH list is in every profile, `none` included: it stops clients from bypassing the gateway's
DNS with a browser or app resolver, so it belongs to the gateway rather than to ad blocking.
Measured on the reference gateway (2026-12-12, `results/outputs/2026-12-12_dns-profiles-memory-timing.txt`): `normal` used about 210 MB and peaked at 450 MB
during the daily list update; `heavy` used about 470 MB and peaked at 700 MB. `extreme` was not
measured; its lists are a little larger than `heavy`. The installer gives vpn-b 1536 MB for
`heavy` and `extreme`. A lookup takes the same time with every profile (81 ms against 79 ms in an
A/B test of 248 names); the time is the trip to the upstream through the VPN exit.

| Upstream | Servers | Filters at the upstream |
|---|---|---|
| `quad9` (default) | `9.9.9.9`, `149.112.112.112` over DoH | malware and phishing |
| `mullvad-tunnel` | `10.64.0.1`, plain DNS inside the WireGuard tunnel | none; only with the `tailscale-mullvad` and `mullvad` providers |
| `mullvad`, `mullvad-adblock`, `mullvad-base`, `mullvad-extended`, `mullvad-all` | `194.242.2.2`, `.3`, `.4`, `.5`, `.9` over DoH | none; ads and trackers; plus malware; plus social media; plus adult and gambling |
| `cloudflare`, `cloudflare-security`, `cloudflare-family` | `1.1.1.1`/`1.0.0.1`, `.2`, `.3` over DoH | none; malware; malware and adult |
| `adguard`, `adguard-family` | `94.140.14.14`/`94.140.15.15`, `94.140.14.15`/`94.140.15.16` over DoH | ads and trackers; plus adult |
| `controld`, `controld-malware`, `controld-ads`, `controld-family` | `76.76.2.0`, `.1`, `.2`, `.4` over DoH | none; malware; ads, trackers and malware; adult |
| `cleanbrowsing-security`, `cleanbrowsing-adult`, `cleanbrowsing-family` | `185.228.168.9`, `.10`, `.168` (and `185.228.169.x`) over DoH | malware and phishing; plus adult; plus mixed content |
| `google` | `8.8.8.8`, `8.8.4.4` over DoH | none |

Every upstream is reached by address, so AdGuard Home needs no bootstrap lookup. OpenDNS is not
offered: its DoH needs the name `doh.opendns.com`, which the DoH list blocks. Mullvad answers
every plain DNS query inside its tunnel with its own unfiltered resolver, whatever address it
was sent to, so the filtered Mullvad options use DoH. Measured through Mullvad Lisbon on
2026-12-12 (`results/outputs/2026-12-12_dns-upstreams.txt`): `mullvad-tunnel` about 52 ms per lookup, Cloudflare 58 to 60 ms,
Control D 74 to 79 ms, CleanBrowsing 79 ms, Quad9, AdGuard, Google and Mullvad DoH 91 to 97 ms.

Change either choice later inside vpn-b, without reinstalling:

```bash
pct exec 311 -- /usr/local/sbin/gw-dns-profile list    # profiles and upstreams with notes
pct exec 311 -- /usr/local/sbin/gw-dns-profile show    # current choice, lists and servers
pct exec 311 -- /usr/local/sbin/gw-dns-profile apply --filters heavy --upstream cloudflare-security
pct set 311 --memory 1536                              # on the host, for heavy and extreme
```

`apply` rewrites the `filters` list and `dns.upstream_dns` in `AdGuardHome.yaml`, records the
choice in `/etc/gw/dns.conf`, removes cached copies of lists the profile does not use, and
restarts AdGuard Home, which downloads the new lists in the background. `gw-check.sh` prints the
recorded profile and checks that the DoH list blocks `dns.google`.

## What the script does

1. Refuses to run unless it is root on a Proxmox host, both container ids are free among LXC
   and VM guests, the chosen storages are active, and both LAN addresses are free (a ping
   reply or an existing container using the address counts as in use).
2. Prints the plan and asks for confirmation. `--yes` skips the question. `--dry-run` runs
   only read-only probes and prints commands.
3. Adds the empty transit bridge to `/etc/network/interfaces` (or finds it in
   `/etc/network/interfaces.d/`), after backing up the file, showing the stanza, asking again,
   and syntax checking with `ifreload -s -a` before `ifreload -a`. A bridge already used by a
   guest is refused; pass a free `--transit-bridge`. An existing stanza is reused only when it
   has `bridge-ports none` and no address.
4. Installs `gateway/host/**` on the host, backing up overwritten files, and enables the fstrim
   timer. The units keep the `gw-fstrim` name, or become `gw-fstrim-<A>-<B>` when another
   `gw-fstrim.service` with different ids already exists. With a WireGuard provider it also
   writes `/etc/modules-load.d/wireguard.conf` and loads the `wireguard` module.
5. Finds or downloads `debian-13-standard_*_amd64.tar.zst` on a template storage. An existing
   template is reused.
6. Creates both containers as unprivileged Debian 13 with `nesting=1`, `/dev/net/tun`,
   2 cores, 1024 MiB RAM (1536 MiB for vpn-b with `heavy` or `extreme`), 0 swap, an 8 GiB rootfs, `onboot=1`, startup order 3 (vpn-a) and
   2 (vpn-b), host timezone, and the reference network layout and tags.
7. Installs `nftables`, `curl`, `ca-certificates`, `ethtool`, `unattended-upgrades` (security
   updates only) and Tailscale from the official Debian trixie repository in both containers.
   vpn-b also gets `python3-minimal`, `apache2-utils` and AdGuard Home in `/opt/AdGuardHome`,
   plus `wireguard-tools` with a WireGuard provider.
8. Copies `gateway/common/**` and the container specific trees with `pct push`, keeping
   `/usr/local/sbin/*` executable, then restarts `systemd-journald` so the copied journald
   drop-in takes effect. With a WireGuard provider it then pushes the variant ruleset and the
   `wg-quick@wg0` drop-in from `gateway/variants/wireguard/`, rewrites the endpoint address and
   port, and writes `/etc/wireguard/wg0.conf` with mode 600. It writes the selected `DOH_MODE`
   into vpn-a's `/etc/gw/doh.conf` and creates `/var/lib/gw` for the address-set caches.
9. Creates `/opt/AdGuardHome/AdGuardHome.yaml` from the example only if it does not exist. The
   `REPLACE_WITH_BCRYPT_HASH` placeholder becomes a bcrypt hash of a random password, and the
   password is written to `/root/adguard-admin.txt` (mode 600) inside vpn-b. It is never
   printed by the script. The AdGuard Home tarball is verified when the release publishes a
   checksum. When none can be verified the install aborts, unless `--allow-unverified` is
   given; the SHA-256 is printed either way.
10. Applies only `/etc/sysctl.d/60-gateway.conf`, installs the AdGuard Home service, and
    enables `nftables` and `udp-gro-forwarding` in both containers, `gw-routing` and
    `gw-shaping` on vpn-a, `AdGuardHome` and `gw-exitwatch` on vpn-b with the add-on or
    `AdGuardHome` and `wg-quick@wg0` with a WireGuard provider, and the fstrim timer on the
    host. `gw-exitwatch` is not enabled with a WireGuard provider because it only moves between
    add-on exit nodes. `gw-shaping` needs `tailscale0`, so a failed start is a warning to retry
    after the Tailscale login. It also enables and starts `gw-ts-update.timer` on both
    containers and `gw-doh-update.timer` on vpn-a.
11. Restores the reference nameservers, writes the Proxmox Notes of both containers and prints
    the manual steps for the selected provider.
12. Runs `install/gw-check.sh --pre-login` and prints its summary. A failure there is a warning
    (the full check needs the logins), not a rollback.

During package installation the containers use the LAN gateway and `1.1.1.1` as temporary
resolvers, because AdGuard Home and the tunnel are not usable yet. The reference nameservers
are restored before the script ends.

The installer also writes a Notes page for each container with `pct set --description`. Open
the container in the Proxmox web UI and choose Notes: it shows the role, addresses, services
and timers, useful commands, important files and the steps after install, filled in with the
values you chose (provider, block list profile, upstream, DoH list, memory). The templates are
`install/notes/vpn-a.md` and `install/notes/vpn-b.md`. The Notes are overwritten on each run.

`gw-exitwatch` is enabled but not started. It moves vpn-b between Mullvad exit nodes and is
only useful after Tailscale is logged in and a Mullvad exit node exists. Starting it earlier
would only log failures every ten seconds. With a WireGuard provider the script does not enable
it.

## Manual steps

The script ends by printing these with the real container ids. They cannot be automated because
they use the Tailscale admin console and a Mullvad account.

1. Log in vpn-b, enable the Mullvad add-on for it in the Tailscale admin console, then select an
   exit node and start the watcher:

   ```bash
   pct exec 311 -- /usr/local/sbin/gw-first-login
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

5. After the logins, run the read-only gateway check from the checkout on the host:

   ```bash
   bash install/gw-check.sh
   ```

With a WireGuard provider, step 1 becomes the tunnel check and the login without an exit node.
The rest of the list is unchanged:

```bash
pct exec 311 -- wg show wg0 latest-handshakes
pct exec 311 -- /usr/local/sbin/gw-first-login
```

`gw-exitwatch` is not enabled in that setup; `wg-quick@wg0` brings the tunnel up at boot.

### Checking the gateway

`install/gw-check.sh` is read-only and can be run at any time from the checkout on the Proxmox
host as root:

```bash
bash install/gw-check.sh               # full check, after the logins
bash install/gw-check.sh --pre-login   # the part that does not need Tailscale
```

It checks that both containers run, that `nftables` is active with a drop policy on input,
forward and output, that the expected units are enabled (including the WireGuard variant
instead of `gw-exitwatch`), and the `doh_v4` and `ts_v4` sizes. Without `--pre-login` it also
checks the Tailscale `BackendState`, that vpn-b's public address differs from the host's, the
Mullvad exit address, and that AdGuard Home blocks `doubleclick.net` while resolving
`example.com`. It prints `[pass]`, `[warn]` and `[fail]` lines plus a summary, and exits
non-zero when a check fails. The installer runs the `--pre-login` variant at the end.

### First login and the kill switch

The first `tailscale up` on vpn-b may need DNS outside the tunnel. The vpn-b firewall only lets
marked Tailscale transport, replies over the transit link and administration leave the container,
so the control plane hostname cannot be resolved through AdGuard Home before an exit node exists.
`gw-first-login`, installed at `/usr/local/sbin/gw-first-login` inside vpn-b, handles this
without ever removing the kill switch:

```bash
pct exec 311 -- /usr/local/sbin/gw-first-login
# arguments are passed to tailscale up, for example:
pct exec 311 -- /usr/local/sbin/gw-first-login --advertise-exit-node
```

It inserts temporary rules at the top of vpn-b's `inet gw` output chain that allow TCP 443 to the
two Quad9 DoH addresses and UDP and TCP port 53 to the LAN gateway only, runs `tailscale up` with
the arguments given, and restores `/etc/nftables.conf` on exit with `systemctl restart nftables`,
whether the login succeeded or failed. The LAN gateway is taken from the default route; set
`GW_LAN_GATEWAY` to override it.
To remove the temporary rule by hand, run `pct exec 311 -- systemctl restart nftables`.

Tailscaled and `gw-routing` now require `nftables.service`, so forwarding never starts before
the firewall is loaded at boot.

## AdGuard Home

The admin interface is `http://<vpn-b LAN address>:3000`, user `admin`. The random password is
inside vpn-b and is never printed during installation:

```bash
pct exec 311 -- cat /root/adguard-admin.txt
```

The admin API on port 3000 answers only from the `ADMIN_HOSTS` set in vpn-b's
`/etc/nftables.conf`. The installer rewrites that set in the pushed copy: it contains the first
IPv4 address of the LAN bridge (the Proxmox host) plus every `--admin-host` address. Add more
addresses with `--admin-host`, or edit the set inside vpn-b and run
`pct exec 311 -- systemctl restart nftables`. The repository copy keeps the reference values.

The installer verifies the AdGuard Home tarball against the release checksum file when one is
published (`.sha256` next to the tarball, otherwise `checksums.txt`). When no checksum can be
verified it aborts and prints the tarball's SHA-256; pass `--allow-unverified` to install anyway
after comparing that hash with the release page.

## Re-running and idempotency

- An existing transit bridge stanza (in `/etc/network/interfaces` or `interfaces.d`) and an
  existing Debian 13 template are reused. The bridge is reused only when no LXC or VM uses it
  and its stanza has `bridge-ports none` with no address; otherwise the script refuses.
- Host files are backed up before they are overwritten. An existing `gw-fstrim.service` with
  other ids triggers `gw-fstrim-<A>-<B>.service` and `.timer` instead of an overwrite.
- The script refuses to continue if either container id already exists as an LXC or VM, or if
  an address is already present in a container config. Remove the containers first to rebuild
  them; the exit trap prints the cleanup commands.
- On any failure after the transit bridge stanza was appended, the exit trap restores
  `/etc/network/interfaces` from the backup and reloads networking with `ifreload -a`. It also
  lists the host files this run installed (`tun.conf`, the fstrim units, `gateway/host/**`) so
  they can be removed before a retry. A failing `die` path prints the same hint.

## Notes and limits

- No Tailscale auth key or other secret is stored in the script or the repository.
- An amd64 host is assumed: the template selection and the AdGuard Home download are amd64 only.
- Root passwords for the containers are not set. Use `pct enter <id>` from the host.
- The fstrim units are generated with the chosen CT ids. If `gw-fstrim.service` already
  belongs to another deployment, the script installs `gw-fstrim-<A>-<B>.service` and `.timer`.
- `tests/test18-leak-sweep.sh` and the other tests hardcode the reference host, SSH key and MAC
  addresses. They are written for the reference deployment, not for a generic one.
- The containers use the host timezone; there is no separate timezone option.
