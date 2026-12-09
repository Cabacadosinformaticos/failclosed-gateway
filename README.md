# Tailscale Mullvad Gateway

[![CI](https://github.com/Cabacadosinformaticos/failclosed-gateway/actions/workflows/ci.yml/badge.svg)](https://github.com/Cabacadosinformaticos/failclosed-gateway/actions/workflows/ci.yml)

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

```mermaid
flowchart LR
    C["Tailnet clients<br/>phone, laptop"] -- "WireGuard (Tailscale)" --> A
    subgraph host["Proxmox host"]
        A["vpn-a (LXC)<br/>exit node<br/>nftables, CAKE"] -- "transit 10.99.0.0/30<br/>internal bridge" --> B["vpn-b (LXC)<br/>AdGuard Home<br/>Mullvad exit node"]
    end
    B -- "WireGuard (Mullvad add-on)" --> M["Mullvad server<br/>pt-lis-wg-201"]
    M --> I(("Internet"))
    B -. "DoH, inside the tunnel" .-> Q["Quad9"]
```

| Container | Role |
|---|---|
| `vpn-a` | Advertises the exit node to the tailnet. Policy routing sends all client traffic to `vpn-b` over a private transit link; nothing from a client may leave by the LAN. Redirects every plain DNS query to AdGuard Home, rejects DoT, known DoH resolvers, QUIC and IPv6. CAKE keeps latency low under load. |
| `vpn-b` | Uses a Mullvad exit node of the Tailscale add-on. Runs AdGuard Home (HaGeZi Pro, AdGuard DNS filter, HaGeZi TIF, DoH list) with Quad9 over DoH as upstream. Its firewall only lets `vpn-a`'s traffic out through the tunnel. `gw-exitwatch` moves to another Mullvad node when Lisbon fails and back when it returns. |

### Why two containers and not one

- **Two trust zones.** `vpn-a` faces the clients; `vpn-b` holds the Mullvad identity and the DNS
  filter. A client that compromises `vpn-a` still finds a second firewall that only forwards into
  the tunnel, and no Mullvad credentials.
- **Two independent kill switches.** Each container drops by default. A routing mistake, a
  restarted daemon or a missing route on one side is caught by the other (tests 4, 16 and 18).
- **No routing conflict.** Tailscale does not document a node that offers an exit node and
  forwards other nodes' traffic through a Mullvad exit node at the same time. Splitting the roles
  gives each node one job and one routing table to reason about.
- **Smaller blast radius for changes.** The provider side can change (another Mullvad node,
  another provider) without touching what clients see.

## Install

On a Proxmox VE 9 host:

```sh
git clone https://github.com/Cabacadosinformaticos/failclosed-gateway.git
bash failclosed-gateway/install/install.sh --dry-run   # show every step, change nothing
bash failclosed-gateway/install/install.sh
```

The installer creates the transit bridge and both containers, installs Tailscale, AdGuard Home
and every file under [`gateway/`](gateway/), then prints the steps that need a person: logging in
to Tailscale, enabling the Mullvad add-on for `vpn-b`, approving `vpn-a` as exit node and setting
the tailnet DNS. Details in [`install/README.md`](install/README.md).

## Documentation

| Document | Content |
|---|---|
| [Architecture](docs/architecture.md) | Packet and DNS paths, boot order, behaviour on each failure |
| [Threat model](docs/threat-model.md) | Assets, adversaries, STRIDE per component, residual risks |
| [Design decisions](docs/design-decisions.md) | Why each choice, and what it costs |
| [Testing methodology](docs/testing-methodology.md) | How the tests are built and how to run them |
| [VPN providers](docs/vpn-providers.md) | The Mullvad add-on against other providers, several exits at once |
| [Initial report](docs/reports/relatorio-inicial.pdf) | Our project proposal for the course (Portuguese) |

## What the tests show

Every claim above is measured. Scripts are in [`tests/`](tests/), raw outputs and screenshots in
[`results/`](results/). Summary in [`results/README.md`](results/README.md).

| Test | Result |
|---|---|
| Leak sweep (18): every frame both containers sent during 2 min of probes, tunnel up and down | 0 leaked of 9 446 |
| DNS leak (3, 18): resolvers that reach a test domain | only Quad9, through the tunnel |
| WebRTC (3, 18): address seen over STUN | only the Mullvad exit |
| Tunnel failures (4), established flows (16), failover (17) | 0 packets outside the tunnel |
| Exit failover (17): Lisbon blocked | Madrid after 56 s, back to Lisbon when it returns |
| Filtering (7): turtlecute ad and tracker hosts | 126 of 126 blocked, 0 of 145 essential hosts |
| Retention (10): canary domains after reboot, on disk and raw volume | 0 traces |
| Throughput (20): gateway vs the Mullvad node on the laptop | 1 371 vs 718 Mbit/s median, 29 vs 28 ms |
| Two clients at once (11) | 1 074 + 402 Mbit/s, phone at its Wi-Fi ceiling |
| CI (every push) | Both real firewalls loaded in network namespaces: 9 kill-switch cases pass |

## The QUIC finding

Some clients stalled every few seconds through the gateway. The cause is the tunnel MTU: the
client side of Tailscale carries 1 280-byte packets, and a QUIC server that sends larger
datagrams and ignores the ICMP "fragmentation needed" reply loses them. Measured per service with
QUIC allowed (test 19): Google sent 23 182 QUIC packets to a phone and none was too big;
ByteDance's CDN (TikTok) sent 335 that were. The gateway now rejects QUIC from clients, so every
app falls back to TCP at once, where the MSS clamp keeps segments within the tunnel.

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
  common/          files installed in both containers (journald, log filters, UDP GRO)
  ct-310-vpn-a/    nftables, sysctl, policy routing (gw-routing), CAKE (gw-shaping)
  ct-311-vpn-b/    nftables, sysctl, AdGuard Home example config, gw-exitwatch
  host/            weekly TRIM of both containers on the Proxmox host
install/           one-command installer for Proxmox VE
tests/             test scripts, numbered as in the test plan
tests/ci/          kill-switch test in network namespaces, run by GitHub Actions
results/           raw outputs and screenshots, named by date and test
docs/              architecture, threat model, decisions, methodology, providers, reports
```

## Known limits

- DoH to a resolver that is not on the block list, by IP, bypasses the filter (not the VPN).
- A process inside a container that can set Tailscale's firewall mark can reach TCP 443 outside
  the tunnel, because Tailscale's own control traffic needs it (test 14).
- Clients need their own kill switch for the moments when they are not connected to the tailnet
  (Android: "Always-on VPN" and "Block connections without VPN").

## Team

- Tiago Cabaça ([@Cabacadosinformaticos](https://github.com/Cabacadosinformaticos)): exit node,
  routing, kill switch, failover, shaping and performance.
- César Rodrigues ([@cesarelder](https://github.com/cesarelder)): containers, AdGuard Home and
  filter lists, DNS enforcement, retention and isolation.

## License

[MIT](LICENSE)
