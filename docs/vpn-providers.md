# VPN providers

This page compares ways to give `vpn-b` an exit, and sketches how the gateway could use several
providers at once. The first part describes what we run. The last section is a proposal: nothing in
it is implemented or tested.

## What we use

The egress is the Tailscale Mullvad add-on. It is a Tailscale feature: Mullvad's servers appear
inside the tailnet as exit nodes, with names such as `pt-lis-wg-201.mullvad.ts.net`. Tailscale
manages the Mullvad keys and bills the add-on. A licence covers a limited number of devices, and the
gateway uses one of them for the whole tailnet. It is a different thing from a Mullvad account of our
own, which we do not use.

On `vpn-b`, `tailscale set --exit-node=pt-lis-wg-201.mullvad.ts.net` is the whole setup. The
forwarded traffic of `vpn-a` leaves through that node, which we confirmed with a Cloudflare trace
(149.88.20.208, country PT). Tailscale does not document forwarding for other devices through an
add-on node, so we tested it before building on it.

What we accept with this choice:

- We choose only among the Mullvad nodes that Tailscale lists. Failover is limited to that list
  (see [design decisions](design-decisions.md), entry 14).
- We do not control the WireGuard configuration of the Mullvad leg. Tailscale does.
- Tailscale can learn from client logs which of our nodes uses which Mullvad server. `vpn-b` runs
  with `--no-logs-no-support`, which turns that log upload off.
- The add-on is in beta and can change.
- One add-on device carries all clients, so Mullvad sees one device and one address.

The measured result is in [test 20](../results/README.md): 1 371 Mbit/s and 29 ms through the
gateway, 718 Mbit/s and 28 ms for the same Mullvad node used directly on the laptop.

## Alternatives

| Option | How `vpn-b` connects | Keys | Server choice | Main trade-off |
|---|---|---|---|---|
| Tailscale Mullvad add-on (ours) | `tailscaled` with a Mullvad exit node | Managed and billed by Tailscale | Nodes Tailscale lists | Least to operate. Tailscale stays in the path of key management. |
| Mullvad account of our own | `wg-quick` with a WireGuard configuration from Mullvad | Created and rotated by us in the Mullvad account | Any Mullvad server | Tailscale no longer sees the exit. We rotate keys and run failover ourselves. |
| Proton VPN | `wg-quick` with a configuration file from the account | Per account and server | The provider's servers | One more account and one more trust party. |
| IVPN | `wg-quick`, same way | Per account | The provider's servers | Same. |
| Any WireGuard provider | `wg-quick`, same way | Provider's | Provider's | Same, plus whatever that provider's terms say. |

Proton VPN, IVPN and other providers are not offered through Tailscale. Mullvad is the one whose
servers Tailscale offers as exit nodes through the add-on. With any other provider, `vpn-b` runs a standard WireGuard
client with the provider's configuration, and the firewall allows only that tunnel.

The installer offers this path: `--provider mullvad`, `--provider proton` or
`--provider wireguard`, with the provider's configuration file passed as `--wg-config PATH`. It is
experimental. The firewall is tested in CI, but the full install has not been run against a live
provider.

We have not compared the providers in our tests. What each of them logs, where its servers are and
which features it adds (port forwarding, multi-hop, server lists) are claims we leave to their own
documentation.

### What the installer does for a standalone tunnel

With a WireGuard provider the installer builds this on `vpn-b`:

- **Firewall.** It pushes `gateway/variants/wireguard/ct-311-vpn-b/etc/nftables.conf` over
  `/etc/nftables.conf`. The forward and output rules name `wg0` where the add-on ruleset names
  `tailscale0`, and masquerade moves to `wg0`. The output chain allows UDP to the provider's
  endpoint on `eth0`. The endpoint is a literal IPv4 address taken from the configuration file,
  never a name, because a lookup would need a path before the tunnel exists. The input DNS accept
  on `tailscale0` and the marked Tailscale transport rules stay, so `tailscaled` keeps serving DNS
  to tailnet clients and the tailnet keeps reaching `vpn-b`.
- **Routing.** `wg-quick` with `AllowedIPs = 0.0.0.0/0` puts its own rules at priority 32764 and
  32765. Tailscale's rules (5210 to 5270) come first, so Tailscale's marked packets keep using the
  main table while `tailscaled` stays for administration and DNS.
- **Configuration.** The installer validates exactly one `[Interface]` and one `[Peer]`, an IPv4
  endpoint, and an `AllowedIPs` entry for `0.0.0.0/0`. It drops `DNS` lines and IPv6 entries from
  `Address` and `AllowedIPs`, then writes `/etc/wireguard/wg0.conf` with mode 600.
- **Services.** It installs `wireguard-tools`, enables `wg-quick@wg0`, and loads the `wireguard`
  module on the host. [`gw-exitwatch`](../gateway/ct-311-vpn-b/usr/local/sbin/gw-exitwatch) stays
  off because it only moves between add-on exit nodes.
- **Unchanged.** `vpn-a`, the clients, AdGuard Home and its Quad9 upstream (it uses the default
  route, which is now `wg0`).

The kill switch is the nftables policy: if `wg0` goes away and a route sends traffic to `eth0`, the
forward and output chains drop it. CI tests this with the real ruleset in network namespaces. The
full install has not been run against a live provider, and failover between provider servers is
not implemented. A blackhole default in the table that leads to `wg0`, as in
[`gw-routing`](../gateway/ct-310-vpn-a/usr/local/sbin/gw-routing), remains a design idea for that
work; the WireGuard ruleset relies on the firewall instead.

## Future work: several providers at once

*Proposed. We have not built or tested any of this.*

**Goal.** Different clients, or different destinations, leave through different providers. If a
provider fails, its traffic moves to another provider. No path outside a tunnel appears at any
point.

### Constraints

- A `tailscaled` selects one exit node. Two add-on exits at once need two nodes. Providers that we
  reach with WireGuard have no such limit, and one container can hold several tunnels.
- `vpn-a` masquerades every client to 10.99.0.1, so `vpn-b` cannot tell clients apart. The decision
  has to be taken on `vpn-a`, where the client's tailnet address is visible before masquerade, and
  carried to `vpn-b`.

### Two ways to build it

**One `vpn-b` with several tunnels.** The transit link grows beyond a /30. `vpn-a` source-NATs each
client group to its own address on the transit link. On `vpn-b`, one routing table per tunnel, each
with a default route through its interface and a blackhole default behind it. An `ip rule from`
the group's address selects the table. The forward chain accepts a group only towards its own
tunnel, so a routing error cannot move a group into another provider's tunnel.

**One container per provider.** Each container has one tunnel, one firewall, one set of keys. `vpn-a`
marks packets in prerouting by client address and routes each mark to the next hop of its container,
with the same blackhole fallback. Keys stay apart, which suits our trust-zone idea. It needs more
containers and more transit links.

For per-destination policy, `vpn-a` can match destination sets in nftables. Feeding those sets from
the DNS answers is possible if AdGuard Home's `ipset` option works with nftables sets. We leave that
option empty today and would have to check it. Domain rules miss traffic that uses a cached
address, and one address can serve several domains.

### Health checks and failover between providers

We would generalise `gw-exitwatch`: one probe loop per tunnel, using the tunnel interface, with the
same 10 s interval and 3 failures. A policy lists an ordered set of providers for each group. When
the first fails, the group's rule moves to the next healthy table. The trial return stays: a timer
tries the preferred provider again.

Two points need a decision per group. A move to another provider changes the exit address and the
country, so established flows break and sites may ask for a new login. And some groups may prefer to
stay closed over using a second provider. The firewall does not change in either case.

### Costs

- **More keys.** One set per provider. In the single-container design they all sit on `vpn-b`.
- **More trust parties.** Each provider sees its share of the traffic. Someone with access to the
  host or to `vpn-b` reaches all of them.
- **DNS consistency.** One AdGuard Home sends its upstream queries through one tunnel. A client that
  exits through provider B while its DNS exits through provider A shows its destinations to A and
  gets answers meant for A's region. The fix is one AdGuard Home per group, each bound to its
  tunnel, with the port 53 redirect on `vpn-a` choosing the instance. That duplicates lists and
  configuration.
- **More tests.** Each test in [testing methodology](testing-methodology.md) runs per tunnel, and
  failover runs for each pair of providers.
- **Terms.** Each provider's terms about sharing one account across devices apply.

The smallest useful first step is a second tunnel that serves as a backup for the add-on, for the
whole tailnet, with no per-client policy. It needs only the failover logic, one more table and one
more firewall pair.
