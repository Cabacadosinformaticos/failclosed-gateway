# Architecture

This page describes how the gateway is built and how a packet crosses it. The overview and the
test summary are in the [README](../README.md). Why we chose each piece is in
[design decisions](design-decisions.md), and what we defend against is in the
[threat model](threat-model.md).

## Components

| Component | What it is |
|---|---|
| Proxmox host | Runs both containers. Holds the transit bridge and the weekly TRIM timer ([`gw-fstrim.timer`](../gateway/host/etc/systemd/system/gw-fstrim.timer)). |
| `vmbr9` | Internal bridge with no physical port. Only the two containers attach to it. Subnet 10.99.0.0/30. |
| `vpn-a` (CT 310) | Debian 13, unprivileged LXC, 2 vCPU, 1 GiB, no swap. Advertises the exit node, rejects what clients must not send, routes everything else to `vpn-b`. |
| `vpn-b` (CT 311) | Same image, 2 vCPU, 1 GiB, no swap. Uses a Mullvad exit node of the Tailscale Mullvad add-on and runs AdGuard Home. |
| Clients | Any device of the tailnet owner's account that is allowed to use exit nodes, for example the laptop and the phone. |

Both containers get `/dev/net/tun` as `dev0`. Tailscale is 1.104.7, started with
`--no-logs-no-support`. AdGuard Home is v0.107.80.

### Addressing

| Interface | `vpn-a` | `vpn-b` |
|---|---|---|
| `eth0` | static address on the LAN 192.168.1.0/24 | static address on the LAN |
| `eth1` | 10.99.0.1/30 on `vmbr9` | 10.99.0.2/30 on `vmbr9` |
| `tailscale0` | tailnet address, MTU 1280 | tailnet address, MTU 1280 |

`eth0` carries only Tailscale's own transport and administration. Client traffic never uses it.
The configuration files are in [`gateway/`](../gateway/): the nftables files
([`vpn-a`](../gateway/ct-310-vpn-a/etc/nftables.conf),
[`vpn-b`](../gateway/ct-311-vpn-b/etc/nftables.conf)), the sysctl files, `gw-routing`,
`gw-shaping`, `gw-exitwatch` and the systemd units.

## Packet path of a client request

![One client request: client to vpn-a over Tailscale, vpn-a to vpn-b over the transit link, vpn-b to the Mullvad exit through the add-on tunnel, then the website. Plain DNS is redirected to AdGuard Home, which asks Quad9 over DoH inside the tunnel.](images/packet-path.svg)

1. **Client.** The Tailscale client sends all IPv4 traffic to `vpn-a`, which it uses as exit node.
   The packets travel in WireGuard, directly on UDP 41641 or through a Tailscale DERP relay.
2. **`eth0` of `vpn-a`.** The input chain accepts UDP 41641 from `eth0`, ICMP, and SSH from two
   administration hosts. `tailscaled` decrypts the packet and it appears on `tailscale0`.
3. **Prerouting.** The `inet gw` prerouting chain answers client IPv6 to non-tailnet addresses with
   a TCP reset or ICMPv6 admin-prohibited. The `ip gw_nat` chain rewrites the destination of every
   TCP and UDP packet to port 53 to 10.99.0.2.
4. **Routing decision.** [`gw-routing`](../gateway/ct-310-vpn-a/usr/local/sbin/gw-routing)
   installs three rules after Tailscale's own (5210 to 5270). Rule 5280 sends traffic to
   192.168.1.0/24 to the main table, 5281 does the same for 10.99.0.0/30, and 5300 sends
   everything else to table 100. Table 100 has a default route via 10.99.0.2 on `eth1` and a
   blackhole default with metric 1000 behind it.
5. **Forward chain on `vpn-a`.** Policy is drop. The chain drops invalid packets, clamps the TCP MSS
   to the route MTU (1240 in practice), accepts established flows only between `tailscale0` and
   `eth1`, rejects client IPv6, port 853, port 443 to the addresses in `doh_v4` and all UDP 443, and
   finally accepts IPv4 from `tailscale0` to `eth1`. A client packet bound for the LAN goes to the
   main table by rule 5280, leaves towards `eth0`, and meets the drop policy.
6. **Postrouting.** `oifname eth1 masquerade` gives the packet the source 10.99.0.1. CAKE on `eth1`
   (`nat dual-srchost`) reads conntrack to see the client's original address.
7. **`vpn-b` forward chain.** It accepts only `eth1` from 10.99.0.1 to `tailscale0`, and only
   for destinations outside the tailnet (`ip daddr != 100.64.0.0/10`), so a client that
   compromises `vpn-a` cannot reach other tailnet nodes through `vpn-b`. The routing decision uses
   Tailscale's table 52, whose default route points at `tailscale0` while an exit node is set.
8. **Postrouting on `vpn-b`.** Masquerade on `tailscale0` for 10.99.0.0/30.
9. **Mullvad.** `tailscaled` on `vpn-b` encrypts the packet for the Mullvad exit node. The
   encrypted packet carries Tailscale's mark (0x80000) and leaves through `eth0` under the narrow
   transport rules (see Address sets). A capture on the bridge shows it as UDP 51820 to the Mullvad server (test 2:
   33 564 of 33 593 packets).
10. **Internet.** The Mullvad server forwards the request. The website sees `pt-lis-wg-201`,
    149.88.20.208 (tests 1 and 18).

The reply takes the reverse path. Each firewall accepts it as an established flow between the
same pair of interfaces, and each masquerade is undone by conntrack.

Tailscale also creates `ip filter` and `ip nat` tables through iptables-nft. A packet must pass every
base chain, so the drop policy of `inet gw` applies on top of them.

## DNS path

Two kinds of query reach AdGuard Home on `vpn-b`:

- **Tailnet DNS.** The tailnet's DNS settings list `vpn-b` as a global nameserver, with "Use with
  exit node" and local DNS override on. The client asks `vpn-b` over the tailnet. Its input chain
  accepts port 53 from `tailscale0`. Other global nameservers in the list do no harm, because
  their queries fall under the next case.
- **Anything else on port 53.** A client with a resolver of its own, or an app that talks to 8.8.8.8,
  goes through the exit node. `vpn-a` rewrites the destination to 10.99.0.2 (step 3). AdGuard Home
  sees the query from 10.99.0.1, so its rate limit is off.

AdGuard Home applies five filters (HaGeZi Pro, AdGuard DNS filter, HaGeZi TIF medium, the HaGeZi
DoH list and the project's own list `gw-extra.txt`, a local file of 17 rules) and five exceptions
in `user_rules`. Blocked names get 0.0.0.0. Query log and statistics are off, and
AAAA answers are disabled. Upstream queries go to Quad9 by DoH to
`https://9.9.9.9/dns-query` and `https://149.112.112.112/dns-query`, in parallel. They leave
through `tailscale0`, so Quad9 sees the Mullvad address. Test 18 confirms it: of the resolvers that
reach a test domain, all belong to the network that hosts Quad9 nodes, and `on.quad9.net` answers
"yes.quad9.net" through the gateway, which only Quad9 does.

What clients cannot do: DoT and DoQ on port 853 are rejected on `vpn-a`, DoH to the 56 resolver
addresses in `doh_v4` is rejected, DoH by name is blocked by the DoH list, and the Firefox canary
domain does not resolve. Test 9 covers each.

## Address sets

Two nftables sets replace what used to be open or hand-typed. Both are maintained by
[`gw-sets`](../gateway/common/usr/local/sbin/gw-sets). Every change is one nft transaction (flush
the set, add the elements), so a set is never empty in between, and a failed check leaves the
previous set and cache in place.

- **`ts_v4`** (both containers). The marked output rules on `eth0` accept TCP 80 and 443 and UDP
  3478 only to a destination in this set. It holds Tailscale's control block 192.200.0.0/24 and log
  block 199.165.136.0/24 from the ruleset file, the DERP relays from `tailscale debug derp-map`
  (93 relays on 11 December) and the addresses of `controlplane.tailscale.com`,
  `login.tailscale.com`, `log.tailscale.com` and `log.tailscale.io`.
  `gw-ts-update.timer` refreshes it every hour and refuses a map with fewer than 10 relays. The
  dynamic entries are cached in `/var/lib/gw`, and the drop-in
  [`20-gw-sets.conf`](../gateway/common/etc/systemd/system/nftables.service.d/20-gw-sets.conf)
  restores them after every load of the ruleset (`gw-sets: set=ts_v4 static=2 dynamic=109
  result=restored` on `vpn-a` after the boot in test 5). A stale set loses a relay or the control
  connection and never lets traffic through. UDP from source port 41641 stays open, because peer
  and Mullvad endpoints are dynamic.
- **`doh_v4`** (`vpn-a`). The forward chain rejects port 443 to it. The default `static` mode uses
  the curated block in `nftables.conf`: 56 resolver addresses, five of them /24 blocks of one
  provider, each also in HaGeZi's DoH IP list or in a provider-owned /24. The `hagezi` mode adds
  HaGeZi's list (1 480 IPv4 addresses on 11 December), downloaded daily by `gw-doh-update.timer`. A
  download is applied only with 500 to 20 000 valid IPv4 entries and none in a private range. A
  failed download falls back to the cached copy, or keeps the previous set when there is none.
  `/etc/gw/doh.conf` holds `DOH_MODE`; `/etc/gw/doh-allow.txt` removes single addresses from the
  download. The installer sets the mode (`--doh-list static|hagezi`). The reference gateway runs
  `static`.

`install/gw-check.sh` reads both sets back (see the installer README).

## Boot order

On `vpn-a`:

1. `nftables.service` loads the rules before `network-pre.target`. Input, forward and output
   already drop. `tailscaled` and `gw-routing` require this unit, so nothing forwards without the
   firewall. Once the ruleset is loaded, `gw-sets restore` puts the cached `ts_v4` (and, on
   `vpn-a`, `doh_v4`) entries back.
2. `udp-gro-forwarding.service` sets `rx-udp-gro-forwarding` on `eth0` and `eth1`.
3. [`gw-routing.service`](../gateway/ct-310-vpn-a/etc/systemd/system/gw-routing.service) runs
   after the network is online and before `tailscaled`. The script adds the blackhole route and the
   three rules first, waits up to 60 s for 10.99.0.1 on `eth1`, then adds the default route. It
   restarts on failure.
4. `tailscaled` starts and creates `tailscale0`.
5. `gw-shaping.service` (bound to `tailscaled`) waits up to 30 s for `tailscale0`, then sets CAKE.

On `vpn-b`: `nftables`, `udp-gro-forwarding`, `tailscaled` (it requires `nftables.service`), then
`gw-exitwatch` (it requires `tailscaled`). AdGuard Home starts as a normal service. If `tailscaled` comes up without an exit
node, `gw-exitwatch` sets Lisbon after three failed checks.

The order matters because test 5 found a bug here. In the first run, `gw-routing` ran before `eth1`
had its address and failed with "Nexthop has invalid gateway". Nothing leaked, but the gateway
stayed closed. The script now waits for the address. In run 2 both containers rebooted under a
client that requested a page every second: 2 requests failed (about 8 s), 110 succeeded, and 0 of
8 973 captured packets went to the page's addresses.

### Shutdown

The ruleset also has to survive the way down. Debian's `nftables.service` runs `nft flush ruleset`
on stop, which left `vpn-b` with forwarding on and no firewall for a moment while it shut down: in
run 3 of test 5 (2 December) one client SYN left by `eth0`. A systemd drop-in
([`10-keep-rules.conf`](../gateway/common/etc/systemd/system/nftables.service.d/10-keep-rules.conf))
empties `ExecStop`, so the rules stay loaded until the container is gone. After the fix, runs 4 and
5 captured every frame of both containers: 0 leaked of 29 862 and of 46 890 frames, with 4 of 104
and 2 of 107 requests failing during the reboot.

## Failures

| Failure | What happens | Evidence |
|---|---|---|
| `tailscaled` stopped on `vpn-b` | No `tailscale0`, so forward and output drop. Clients time out. Back about 10 s after it starts. | Test 4a. Test 18 phase 2 (2 December): down 55 s, nothing reached the Internet (15 of 15 probes as expected), Lisbon again 2 s after the start. |
| Exit node removed on `vpn-b` | Table 52 has no default. The packet would go to `eth0` and is dropped. | Test 4b, recovery about 5 s. |
| Mullvad server unreachable | Same drop. | Test 4c, about 5 s. |
| Lisbon down | `gw-exitwatch` pings three resolvers every 10 s. After 3 failures it moves along Lisbon, Madrid, Barcelona, Bordeaux. | Test 17: Madrid after 55 s, Lisbon again when it returns, 0 leaked of 45 897 frames. |
| Transit link down on `vpn-a` | Link-down routes are ignored, so the blackhole applies and connections fail at once. | Test 4d. |
| Route changes under a live flow | Established packets are accepted only between the allowed interface pairs, so a rerouted packet is dropped. | Test 16: 0 packets outside the tunnel. |
| Reboot of both containers | The firewall is up before the network and stays up until shutdown ends. | Test 5, runs 4 and 5: 0 leaked of 29 862 and 46 890 frames. |
| AdGuard Home stops | Port 53 on `vpn-b` has no listener, so queries fail. Nothing falls back to another resolver. | Test 21, run 2: name lookups failed about 40 s, the exit stayed Mullvad. |
| `vpn-a` down | Clients cannot reach their exit node. `vpn-b` is unaffected. | Test 21, run 2: no Internet about 27 s, DNS kept working, 0 leaked of 196 581 frames. |

In every tested case the capture on the host bridge shows no leaked frame or plain packet from either container (tests 4 and 16 count packets to the test destinations, tests 5, 17 and 18 classify every frame).
The tests and their scripts are described in [testing methodology](testing-methodology.md).
