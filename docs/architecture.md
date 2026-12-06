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

```mermaid
sequenceDiagram
    participant C as Client
    participant A as vpn-a
    participant B as vpn-b
    participant M as Mullvad exit
    participant S as Website
    C->>A: Tailscale WireGuard, MTU 1280
    Note over A: tailscale0, IPv6 and QUIC rejected,<br/>port 53 DNAT to 10.99.0.2,<br/>rule 5300 to table 100
    A->>B: IPv4 on eth1, source 10.99.0.1
    Note over B: forward only to tailscale0,<br/>table 52, masquerade
    B->>M: WireGuard of the add-on, UDP 51820 via eth0
    M->>S: request from the Mullvad address
    S-->>C: reply, same path in reverse
    alt plain DNS (port 53)
        A->>B: DNAT to AdGuard Home on 10.99.0.2
        B->>M: DoH to Quad9 inside the tunnel
    end
```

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
   `eth1`, rejects client IPv6, port 853, port 443 to the listed DoH resolvers and all UDP 443, and
   finally accepts IPv4 from `tailscale0` to `eth1`. A client packet bound for the LAN goes to the
   main table by rule 5280, leaves towards `eth0`, and meets the drop policy.
6. **Postrouting.** `oifname eth1 masquerade` gives the packet the source 10.99.0.1. CAKE on `eth1`
   (`nat dual-srchost`) reads conntrack to see the client's original address.
7. **`vpn-b` forward chain.** It accepts only `eth1` from 10.99.0.1 to `tailscale0`. The routing
   decision uses Tailscale's table 52, whose default route points at `tailscale0` while an exit
   node is set.
8. **Postrouting on `vpn-b`.** Masquerade on `tailscale0` for 10.99.0.0/30.
9. **Mullvad.** `tailscaled` on `vpn-b` encrypts the packet for the Mullvad exit node. The
   encrypted packet carries Tailscale's mark (0x80000) and leaves through `eth0` under the narrow
   transport rules. A capture on the bridge shows it as UDP 51820 to the Mullvad server (test 2:
   33 564 of 33 593 frames).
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

AdGuard Home applies four lists (HaGeZi Pro, AdGuard DNS filter, HaGeZi TIF medium and the HaGeZi
DoH list) and a few custom rules. Blocked names get 0.0.0.0. Query log and statistics are off, and
AAAA answers are disabled. Upstream queries go to Quad9 by DoH to
`https://9.9.9.9/dns-query` and `https://149.112.112.112/dns-query`, in parallel. They leave
through `tailscale0`, so Quad9 sees the Mullvad address. Test 18 confirms it: of the resolvers that
reach a test domain, all belong to the network that hosts Quad9 nodes.

What clients cannot do: DoT and DoQ on port 853 are rejected on `vpn-a`, DoH to the 18 listed
resolver entries is rejected, DoH by name is blocked by the DoH list, and the Firefox canary
domain does not resolve. Test 9 covers each.

## Boot order

On `vpn-a`:

1. `nftables.service` loads the rules before `network-pre.target`. Input, forward and output
   already drop.
2. `udp-gro-forwarding.service` sets `rx-udp-gro-forwarding` on `eth0` and `eth1`.
3. [`gw-routing.service`](../gateway/ct-310-vpn-a/etc/systemd/system/gw-routing.service) runs
   after the network is online and before `tailscaled`. The script adds the blackhole route and the
   three rules first, waits up to 60 s for 10.99.0.1 on `eth1`, then adds the default route. It
   restarts on failure.
4. `tailscaled` starts and creates `tailscale0`.
5. `gw-shaping.service` (bound to `tailscaled`) waits up to 30 s for `tailscale0`, then sets CAKE.

On `vpn-b`: `nftables`, `udp-gro-forwarding`, `tailscaled`, then `gw-exitwatch` (it requires
`tailscaled`). AdGuard Home starts as a normal service. If `tailscaled` comes up without an exit
node, `gw-exitwatch` sets Lisbon after three failed checks.

The order matters because test 5 found a bug here. In the first run, `gw-routing` ran before `eth1`
had its address and failed with "Nexthop has invalid gateway". Nothing leaked, but the gateway
stayed closed. The script now waits for the address. In the second run both containers rebooted
under a client that requested a page every second: 2 requests failed (about 8 s), 103 succeeded,
and 0 of 8 973 captured frames went to the page's addresses.

## Failures

| Failure | What happens | Evidence |
|---|---|---|
| `tailscaled` stopped on `vpn-b` | No `tailscale0`, so forward and output drop. Clients time out. Back about 10 s after it starts. | Test 4a. Test 18 phase 2: down 109 s, nothing reached the Internet (15 of 15 probes as expected), Lisbon again 14 s after the start. |
| Exit node removed on `vpn-b` | Table 52 has no default. The packet would go to `eth0` and is dropped. | Test 4b, recovery about 5 s. |
| Mullvad server unreachable | Same drop. | Test 4c, about 5 s. |
| Lisbon down | `gw-exitwatch` pings three resolvers every 10 s. After 3 failures it moves along Lisbon, Madrid, Barcelona, Bordeaux. | Test 17: Madrid after 56 s, Lisbon again when it returns. |
| Transit link down on `vpn-a` | Link-down routes are ignored, so the blackhole applies and connections fail at once. | Test 4d. |
| Route changes under a live flow | Established packets are accepted only between the allowed interface pairs, so a rerouted packet is dropped. | Test 16: 0 packets outside the tunnel. |
| Reboot of both containers | The firewall is up before the network. | Test 5. |
| AdGuard Home stops | Port 53 on `vpn-b` has no listener, so queries fail. Nothing falls back to another resolver. | Not tested. |
| `vpn-a` down | Clients cannot reach their exit node. `vpn-b` is unaffected. | Not tested. |

In every tested case the capture on the host bridge shows 0 plain packets from either container.
The tests and their scripts are described in [testing methodology](testing-methodology.md).
