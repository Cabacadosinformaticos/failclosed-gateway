# Fail-closed Gateway

[![CI](https://github.com/Cabacadosinformaticos/failclosed-gateway/actions/workflows/ci.yml/badge.svg)](https://github.com/Cabacadosinformaticos/failclosed-gateway/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Cabacadosinformaticos/failclosed-gateway)](https://github.com/Cabacadosinformaticos/failclosed-gateway/releases/latest)
[![License: MIT](https://img.shields.io/github/license/Cabacadosinformaticos/failclosed-gateway)](LICENSE)
[![Proxmox VE 9](https://img.shields.io/badge/Proxmox%20VE-9-E57000?logo=proxmox&logoColor=white)](install/README.md)
[![Debian 13](https://img.shields.io/badge/Debian-13-A81D33?logo=debian&logoColor=white)](docs/architecture.md)
![Tailscale](https://img.shields.io/badge/Tailscale-exit%20node-242424?logo=tailscale&logoColor=white)
![Mullvad](https://img.shields.io/badge/Mullvad-WireGuard-294D73?logo=mullvad&logoColor=white)
![AdGuard Home](https://img.shields.io/badge/AdGuard%20Home-DNS%20filter-68BC71?logo=adguard&logoColor=white)
![nftables](https://img.shields.io/badge/nftables-kill%20switch-555555)

A shared exit node for a Tailscale network. Every device that picks it as its exit node leaves
the Internet through a Mullvad server, with DNS filtered by AdGuard Home, a kill switch that
holds from boot, and nothing about the clients written to disk.

This is our group project for Segurança Informática (5th semester, 2026-2027), built and tested
on a Proxmox host at home.

## Why

The Tailscale Mullvad add-on gives Mullvad exit nodes to the devices of a tailnet, but each device
has to be enabled one by one, a subscription covers a limited number of devices, and each device
gets only what the add-on does: no filtering, no control over DNS, no kill switch of its own.

This gateway uses one add-on slot and serves the whole tailnet. A phone, a laptop or a TV box only
selects `vpn-a` as exit node and gets:

- a Mullvad exit address, with automatic failover to other Mullvad nodes;
- ad, tracker and malware filtering for every app, not just the browser;
- no IPv6, QUIC or encrypted-DNS path around the filter;
- a fail-closed path: if any part of the chain breaks, traffic stops instead of leaking.

## Architecture

![Clients reach vpn-a over Tailscale; vpn-a forwards only to vpn-b over a private transit link; vpn-b sends everything through the Mullvad add-on tunnel. Direct paths to the LAN or the Internet are dropped on both containers.](docs/images/architecture.svg)

| Container | Role |
|---|---|
| `vpn-a` | Advertises the exit node to the tailnet. Policy routing sends all client traffic to `vpn-b` over a private transit link; nothing from a client may leave by the LAN. Redirects every plain DNS query to AdGuard Home, rejects DoT, DoH to 56 known resolver addresses, QUIC and IPv6. CAKE shares the link per client without a rate cap. |
| `vpn-b` | Uses a Mullvad exit node of the Tailscale add-on. Runs AdGuard Home with one of five block list profiles chosen at install (default `normal`: HaGeZi Pro, AdGuard DNS filter, HaGeZi TIF, DoH list and the project's own list) and Quad9 over DoH as the default upstream. Its firewall only lets `vpn-a`'s traffic out through the tunnel. `gw-exitwatch` moves to another Mullvad node when Lisbon fails and back when it returns. |

### Why two containers and not one

- **Two trust zones.** `vpn-a` faces the clients; `vpn-b` holds the node key the add-on is tied to and the DNS
  filter. A client that compromises `vpn-a` still finds a second firewall that only forwards into
  the tunnel, and no add-on node key.
- **Two independent kill switches.** Each container drops by default. A routing mistake, a
  restarted daemon or a missing route on one side is caught by the other (tests 4, 16 and 18).
- **No routing conflict.** Tailscale does not document a node that offers an exit node and
  forwards other nodes' traffic through a Mullvad exit node at the same time. Splitting the roles
  gives each node one job and one routing table to reason about.
- **Smaller blast radius for changes.** The provider side can change (another Mullvad node,
  another provider) without touching what clients see.

## Install

On a Proxmox VE 9 host, as root, in one line:

```sh
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Cabacadosinformaticos/failclosed-gateway/main/install/bootstrap.sh)"
```

It downloads the repository tarball for the latest release tag (or `main`; set `GW_REF` to pick
a tag or branch), runs the installer, and needs only `curl` and `tar`. Preview it without
changing anything with `bash -c "$(curl -fsSL https://raw.githubusercontent.com/Cabacadosinformaticos/failclosed-gateway/main/install/bootstrap.sh)" _ --dry-run`.

Or clone the repository and run the installer from the checkout:

```sh
git clone https://github.com/Cabacadosinformaticos/failclosed-gateway.git
bash failclosed-gateway/install/install.sh --dry-run   # show every step, change nothing
bash failclosed-gateway/install/install.sh
```

The installer creates the transit bridge and both containers, installs Tailscale, AdGuard Home
and every file under [`gateway/`](gateway/), then prints the steps that need a person: logging in
to Tailscale, enabling the Mullvad add-on for `vpn-b`, approving `vpn-a` as exit node and setting
the tailnet DNS. Useful options: `--admin-host IP` (repeatable) also admits an address to the
firewall administration, `--doh-list static|hagezi` picks the DoH block list of `vpn-a` (`static` by
default), `--filters none|minimal|normal|heavy|extreme` and `--upstream NAME` pick the AdGuard Home
block lists and upstream DNS (`normal` and `quad9` by default) and `--allow-unverified` permits an AdGuard Home download without a verifiable checksum.
The installer ends with `install/gw-check.sh --pre-login`; after the logins, run
`bash install/gw-check.sh` on the host for the full read-only check (18 passed, 0 failed on the
reference host). Details in [`install/README.md`](install/README.md).

## Documentation

| Document | Content |
|---|---|
| [Architecture](docs/architecture.md) | Packet and DNS paths, boot order, behaviour on each failure |
| [Threat model](docs/threat-model.md) | Assets, adversaries, STRIDE per component, residual risks |
| [Design decisions](docs/design-decisions.md) | Why each choice, and what it costs |
| [Testing methodology](docs/testing-methodology.md) | How the tests are built and how to run them |
| [VPN providers](docs/vpn-providers.md) | The Mullvad add-on against other providers, several exits at once |
| [Screenshots](docs/screenshots/README.md) | The Proxmox web interface and terminal output of the reference gateway |
| [Initial report](docs/reports/relatorio-inicial.pdf) | Our project proposal for the course (Portuguese) |
| [Final report](docs/reports/relatorio-final.pdf) | Design, methodology and the results of every test (Portuguese) |

## What the tests show

Every claim above is measured. Scripts are in [`tests/`](tests/), raw outputs and screenshots in
[`results/`](results/). Summary in [`results/README.md`](results/README.md).

| Test | Result |
|---|---|
| Leak sweep (18): every frame both containers sent while the probes ran, tunnel up and down | 0 leaked of 20 248 frames; 15 of 15 probes pass with the tunnel up and down. A positive control (3 frames let out on purpose) was caught 3 of 3. Rerun with the address sets (11 December): 15 of 15 probes, 0 leaked of 10 225 frames |
| DNS leak (3, 18): resolvers that reach a test domain | only Quad9, through the tunnel (`on.quad9.net` check) |
| WebRTC (3, 18): address seen over STUN | only the Mullvad exit |
| Tunnel failures (4), established flows (16) | 0 packets to the test destinations |
| Boot (5): both containers rebooted under a client, after the shutdown fix | 0 leaked of 29 862 and of 46 890 frames; 4 of 104 and 2 of 107 page requests failed during the reboot. Rerun with the address sets (11 December): 0 leaked of 656 052 frames, 3 of 106 requests failed, sets restored from the cache at boot |
| Service failures (21): AdGuard Home stopped 40 s, then `vpn-a` crashed | DNS failed about 40 s and the exit stayed Mullvad; no Internet about 27 s; home address never seen; 0 leaked of 196 581 frames. A browser on the client sent one clear query to the house resolver in an earlier run (see the threat model) |
| Exit failover (17): Lisbon blocked | Madrid after 55 s, back to Lisbon when it returns; 0 leaked of 45 897 frames |
| Filtering (7): turtlecute ad and tracker hosts | 126 of 126 blocked, with the `normal` lists and again with `heavy` (12 December); 145 of 146 essential hosts resolve, the other is Quad9's DoH name, blocked on purpose |
| Filtering (7): superadblocktest.com, 482 host probes | 410 blocked (score 81) before the project's own list, 425 blocked (score 85) after it. The 57 still reachable are left open on purpose |
| Bypass mark (14): marked sockets inside both containers | Before the address sets, marked TCP 443 and 80 to 1.1.1.1 connected. Now nothing connects outside `ts_v4`; marked TCP 443 to a Tailscale control address and to a DERP relay still connects |
| Retention (10): canary domains after reboot, on disk and raw volume | 0 traces |
| Throughput (20): gateway vs the Mullvad node on the laptop vs no VPN | median 1 371 Mbit/s (542 to 1 402) vs 718 (561 to 739) vs 1 970 (1 933 to 1 973); 29, 28 and 4 ms |
| Load (15): three 20 s downloads from the laptop | median 1 075 Mbit/s (866 to 1 355); each container used about one core at full speed (average 68 to 99 %, peak 114 %) |
| Two clients at once (11) | 1 074 + 402 Mbit/s, phone at its Wi-Fi ceiling |
| CI (every push) | Both real firewalls loaded in network namespaces: 9 kill-switch cases, each with a listener so it can fail, cases for the DoH and Tailscale address sets and `gw-sets`, and a negative control that removes the rules and requires the blocked cases to get through (34 PASS lines) |

## Screenshots

The installer's block list profile screen and `vpn-b` in the Proxmox web interface, with the Notes
the installer writes for each container. More, from the Proxmox host and both containers, in
[`docs/screenshots/`](docs/screenshots/README.md).

![Installer screen with the five block list profiles](docs/screenshots/term-menu-profiles-text.png)

![vpn-b in the Proxmox web interface, with its Notes](docs/screenshots/pve-ct311-summary.png)

## The QUIC finding

In daily use, short-video apps paused every few seconds through the gateway. The client side of
Tailscale carries 1 280-byte packets, and a QUIC server that sends larger datagrams loses them
unless it reacts to the ICMP "fragmentation needed" reply. Measured per service with QUIC allowed
for 10 minutes on a phone (test 19): Google sent 23 182 QUIC packets and none was too big for the
tunnel; ByteDance's CDN (TikTok) sent 3 669, and 335 of them were. The gateway now rejects QUIC
from clients, so every app uses TCP from the start, where the MSS clamp keeps segments within the
tunnel, and the pauses stopped.

## VPN provider options

The egress is the Tailscale Mullvad add-on, not a Mullvad account on its own: Mullvad's servers
appear in the tailnet as exit nodes and `vpn-b` uses one of them. That keeps all key management
inside Tailscale.

Other providers (Proton VPN, IVPN, any WireGuard provider) are not offered through Tailscale. With
them, `vpn-b` would run the provider's WireGuard configuration directly and the same firewall
would allow only that tunnel out. `vpn-a` and the clients would not change. Several providers at
once, chosen per client or used as backups for each other, are a natural extension.

## Repository layout

```
gateway/
  common/          files installed in both containers (journald, log filters, UDP GRO, gw-sets and its timer)
  ct-310-vpn-a/    nftables, sysctl, policy routing (gw-routing), CAKE (gw-shaping), DoH list settings
  ct-311-vpn-b/    nftables, sysctl, AdGuard Home example config and own list, gw-exitwatch
  host/            weekly TRIM of both containers on the Proxmox host
install/           one-command installer for Proxmox VE and the read-only gw-check
tests/             test scripts, numbered as in the test plan
tests/ci/          kill-switch test in network namespaces, run by GitHub Actions
results/           raw outputs and screenshots, named by date and test
docs/              architecture, threat model, decisions, methodology, providers, reports
```

## Known limits

- DoH to a resolver whose address is not on the block list bypasses the filter (not the VPN). The
  list has 56 resolver addresses; the optional `hagezi` mode adds HaGeZi's list (1 480 IPv4
  addresses on 11 December). The reference gateway runs the static mode.
- A process inside a container that can set Tailscale's firewall mark can still send UDP from
  source port 41641 to any address outside the tunnel, because peer endpoints are dynamic.
  `tailscaled` holds that port, so test 14 cannot exercise it. TCP 80 and 443 and UDP 3478 with
  the mark reach only the Tailscale control, log and DERP addresses in `ts_v4` (test 14,
  11 December). Setting the mark needs root inside the container.
- Tests 1 to 21 ran with the `normal` block list profile. The reference gateway runs `heavy` since
  12 December; with it we measured memory, lookup time, gw-check and test 7, not the other tests.
  `extreme` was only checked for a valid configuration, and needs more than 1 GB of memory.
- Clients need their own kill switch for the moments when they are not connected to the tailnet
  (Android: "Always-on VPN" and "Block connections without VPN").

## Team

- Tiago Cabaça ([@Cabacadosinformaticos](https://github.com/Cabacadosinformaticos)): exit node,
  routing, kill switch, failover, shaping and performance, the leak and failure tests, CI and the
  WireGuard variant.
- César Rodrigues ([@cesarelder](https://github.com/cesarelder)): AdGuard Home and filter lists,
  block list profiles, DNS enforcement and address sets, retention, the threat model, the installer
  and gw-check.

We ran the tests together, in joint sessions from the same laptop and the same Proxmox host.

## License

[MIT](LICENSE)
