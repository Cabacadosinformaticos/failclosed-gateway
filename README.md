# Tailscale Mullvad Gateway

A shared exit node for a Tailscale network: clients that pick it leave the Internet through a
Mullvad server of the Tailscale add-on, with DNS filtered by AdGuard Home and a kill switch.

This is our group project for Segurança Informática (5th semester, 2026-2027). The proposal is in
[`docs/reports/relatorio-inicial.pdf`](docs/reports/relatorio-inicial.pdf) (Portuguese).

## Status

The prototype runs on our Proxmox host and the first tests pass. Two LXC containers:

- `vpn-a` is the exit node the clients use. It forwards everything to `vpn-b` over a private
  transit link and drops anything that would leave by the LAN.
- `vpn-b` uses a Mullvad exit node and runs AdGuard Home.

## Layout

```
gateway/   configuration files, by container, as installed under /
tests/     test scripts
results/   outputs and screenshots of the test runs
docs/      reports, figures and our research notes
```
