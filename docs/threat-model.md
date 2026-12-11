# Threat model

We model the gateway with STRIDE, applied to each component and each trust boundary of the
[architecture](architecture.md). The main attacker goal is simple: make traffic or DNS of a client
reach the Internet outside Mullvad. Every control below has a test that tries to break it, listed
in [testing methodology](testing-methodology.md). Raw results are in
[`results/`](../results/README.md).

## Assets

| Asset | Why it matters |
|---|---|
| Content and destinations of client traffic | What the clients do online. |
| The public address of the home line | It identifies the household to every site. |
| DNS queries of the clients | Each query names a site before the visit. |
| Node keys of `vpn-a` and `vpn-b` | They give access to the tailnet and, on `vpn-b`, to the Mullvad exit. |
| Administration of the containers and of AdGuard Home | SSH on both, the web interface on `vpn-b`. |
| Availability of the exit | If it stops, every client loses the Internet. |
| Records of client activity | We choose to hold none, so there is nothing to protect or hand over. |

## Who may use the gateway

Tailscale authenticates every peer with its node key. `vpn-a` serves any device of the tailnet
owner's account that is allowed to use exit nodes. We make no further distinction between those
devices.

## Adversaries

**ISP and local network.** Watches the home line, and the network each client sits on. On the home
line it should see Tailscale transport and WireGuard to one Mullvad server, and nothing else. The
host capture shows exactly that: in the leak sweep (test 18), every one of 20 248 frames from the
two containers is tunnel traffic, Tailscale coordination or LAN housekeeping, and 0 leak (9 446 frames and 0 leaks in the first run). The same run
has a positive control: three frames let out on purpose were classified as leaks, 3 of 3. The network where a client sits sees Tailscale's WireGuard to
`vpn-a`. If that network is hostile, route-based attacks on the client (TunnelVision, TunnelCrack)
are outside the gateway's reach.

**Websites and trackers.** See the Mullvad address, not the home address (tests 1, 3, 18). They also
try WebRTC, IPv6 and DNS side channels. The DNS filter blocks 126 of 126 hosts of the turtlecute
list (test 7). What a filter by name cannot stop remains: first-party trackers, cookies and
fingerprinting.

**A malicious or compromised client.** It can send anything into `tailscale0` on `vpn-a`. It may try
the LAN, the transit link, the administration ports, DNS or DoH outside the filter, or all the
bandwidth. It has no way to set Tailscale's firewall mark, because only a process inside a container can.

**The VPN provider.** Mullvad sees destinations and volumes of one device (`vpn-b`), with every
client merged behind one address. Tailscale manages the keys, and sees which node connects to
which Mullvad server unless the node withholds logs. `vpn-b` runs with `--no-logs-no-support`.
Quad9 sees queries from the Mullvad address.

**Someone with access to the host.** A root user on the Proxmox host reads container memory,
captures on `vmbr9` and edits files. We assume the host is not compromised. What we can do is keep
nothing about clients on disk (test 10).

## Trust boundaries

1. Client to `vpn-a`: Tailscale WireGuard over any network.
2. `vpn-a` and `vpn-b` to the LAN (`eth0`): only Tailscale transport and administration cross it.
3. `vpn-a` to `vpn-b` over `vmbr9`: plain IPv4. The bridge has no physical port.
4. `vpn-b` to Mullvad: WireGuard through the add-on.
5. `vpn-b` to Quad9: DoH, inside the Mullvad tunnel.
6. Containers to the host: unprivileged LXC with a shared kernel.
7. Containers to Tailscale's control plane: TLS on 443.

## STRIDE per component

| Component | Threat | Control | Test |
|---|---|---|---|
| Client link | S: a device without a node key uses `vpn-a` | Tailscale node keys and WireGuard authentication | none (relies on Tailscale) |
| Client link | T: hostile network rewrites the client's routes | Out of scope on the gateway. The client needs its own kill switch | none (residual) |
| `vpn-a` | I: client IPv6 leaves | `prerouting` rejects it with a TCP reset or ICMPv6 admin-prohibited, `forward` repeats it, no IPv6 on `eth0` and `eth1` | 6, 18 |
| `vpn-a` | I: DNS, DoT or DoH outside AdGuard Home | DNAT of port 53, reject of port 853 and of DoH to the 56 resolver addresses in `doh_v4` (optionally plus HaGeZi's list) | 3, 9, 18 |
| `vpn-a` | I: a packet leaves by `eth0` when routing breaks | Blackhole in table 100, link-down routes ignored, forward accepts only `tailscale0` to `eth1` | 4d, 5, 16 |
| `vpn-a` | I: boot window without rules | nftables loads before the network. `gw-routing` installs the blackhole first | 5 |
| `vpn-a` | E: client reaches LAN, host or admin ports | Forward policy drop, input accepts only UDP 41641 and SSH from two hosts | 18 (no other LAN frame), 12 |
| `vpn-a` | D: one client takes all bandwidth | CAKE with `dual-srchost` and `dual-dsthost`. Fairness under contention is untested: we collected no `tc` statistics | 11 (partial) |
| `vpn-a` | D: stalls from MTU 1280 | MSS clamp, client QUIC rejected | 15, 19 |
| `vpn-a` | T: a reload removes Tailscale's rules | `destroy table` on our tables only | checked after reload, no test number |
| Transit link | T, I: another party reads or injects | Bridge without physical port, `vpn-b` forwards only from 10.99.0.1 | none (assumption: host not compromised) |
| `vpn-b` | I: forwarded traffic leaves other than through Mullvad | Forward only to `tailscale0`, output only to `tailscale0` or to `vpn-a`, established flows by interface pair | 4a to 4c, 5, 16, 17, 18 |
| `vpn-b` | E: a client that compromises `vpn-a` reaches other tailnet nodes through `vpn-b` | Forward only for destinations outside the tailnet (`ip daddr != 100.64.0.0/10`) | none (rule added on 2 December) |
| `vpn-a`, `vpn-b` | I: shutdown window without rules | The ruleset stays loaded until shutdown ends (no flush on stop). `tailscaled` and `gw-routing` require `nftables.service` | 5 (runs 3 to 5) |
| `vpn-a`, `vpn-b` | E: a marked socket sends data outside the tunnel | Mark accepted only on UDP source port 41641, and on TCP 80 and 443 and UDP 3478 only to addresses in `ts_v4` (Tailscale control, log and DERP) | 14 |
| `vpn-a`, `vpn-b` | D: `ts_v4` or `doh_v4` is stale or corrupted | `gw-sets` validates entries, applies a set in one nft transaction, keeps the previous set on failure and restores the cache at boot. A stale `ts_v4` loses a relay or the control connection and never lets traffic through | 5, 14 |
| `vpn-b` | D: the Lisbon exit fails | `gw-exitwatch` moves to Madrid, Barcelona or Bordeaux | 17 |
| `vpn-a` | D: `vpn-a` crashes | The client has no Internet until it is back (about 27 s in the test) and nothing leaves by another path. DNS still works, because the client reaches `vpn-b`'s DNS directly over the tailnet | 21 |
| AdGuard Home | I: query history exposed | No query log, no statistics, volatile journal, log filters, no swap | 10 |
| AdGuard Home | D: AdGuard Home stops | Name lookups fail until it is back (about 40 s in the test), the exit stays Mullvad and no test name goes to another resolver. The service has `Restart=always` with 10 s. A manual stop is not restarted | 21 |
| AdGuard Home | I: a client program falls back to the LAN resolver when tailnet DNS fails | None on the gateway: the client has LAN access, so it can reach the house resolver. Client-side remedies below | 21 (one clear query seen, not reproduced) |
| AdGuard Home | I: upstream queries bypass the tunnel | `vpn-b` sends its own traffic only through `tailscale0` | 3, 18 |
| AdGuard Home | T: a list changes or breaks services | Lists fetched over HTTPS from fixed sources, a local own list (`gw-extra.txt`), coverage re-measured | 7, 8 |
| AdGuard Home | E: a client reaches the web interface | Port 3000 accepted only from two LAN hosts, not on `eth1` or `tailscale0` | 12 |
| Mullvad and Tailscale | I: provider sees client activity | One device behind the add-on, no client identity, no client logs | none (trust) |
| Containers | E: escape to the host | Unprivileged LXC | none (residual) |

The `vpn-a` forward chain also rejects UDP 443 from clients. Test 19 gives the reason: the tunnel
carries 1 280-byte packets and one CDN sends larger QUIC datagrams.

## Attack tree for the main goal

The goal "client traffic or DNS leaves outside Mullvad" has four first-level branches: IPv6 (rejected
in two chains, tests 6 and 18), DNS (redirect, blocks, upstream only in the tunnel, tests 3, 9 and
18), tunnel failure or boot (two firewalls that drop by default, tests 4, 5, 16, 17 and 18) and the
client's own routing (not in the gateway's control, so residual).

## Residual risks

**DoH by IP to an unlisted resolver.** The `doh_v4` set holds 56 resolver addresses (it held 18
when test 9 found that AliDNS at 223.5.5.5 answered with HTTP 200; that address is in the set now).
A client that sends DoH to a resolver at an address outside the set avoids the filter. The optional
`hagezi` mode adds HaGeZi's DoH IP list (1 480 IPv4 addresses on 11 December), which narrows the gap
and carries a small risk of blocking a site that shares an address; `/etc/gw/doh-allow.txt` lists
exceptions. The reference gateway runs the static mode. A resolver at an address that no list
knows still passes in both modes. The query still leaves through Mullvad. It is not a leak of the
home address, only a bypass of the filtering. Clients that use HTTP/3 for DoH are stopped by the
QUIC reject. On 11 December the client check rejected CleanBrowsing (185.228.168.9, new in the list)
and 1.1.1.1. Test 9 as a whole was not repeated.

**Tailscale's firewall mark still opens one case.** Until 11 December a process in a container that
could set mark 0x80000 could send outside the tunnel on the ports Tailscale's own traffic needs:
TCP 80 and 443, UDP 3478 and UDP from source port 41641. Test 14 on 2 December showed marked TCP 443
and 80 connecting to 1.1.1.1, and TCP 80 reaching a LAN host. Since 11 December the first three
require a destination in the `ts_v4` set: Tailscale's control (192.200.0.0/24) and log
(199.165.136.0/24) blocks and the DERP relays from `tailscale debug derp-map` (93 relays), refreshed
every hour. The rerun of test 14 inside both containers got no connection for every marked case
outside the set, and the positive control (marked TCP 443 to 192.200.0.101 and to a DERP relay)
still connected. What remains is UDP from source port 41641, which the firewall lets out to any
address because peer endpoints are dynamic. Test 14 cannot exercise it, because `tailscaled` holds
the port, but a process that could bind it and set the mark would leave the tunnel by UDP. A marked
socket also still reaches the addresses in `ts_v4`. Setting the mark needs root inside the
container.

**Client DNS can fall back to the house resolver.** In test 21, with AdGuard Home stopped on `vpn-b`,
the laptop sent one query in clear to the house resolver (192.168.1.215), which resolves through the
home connection: A and AAAA for a site visited in Microsoft Edge, at 20:25:45 in run 1. The test
names, resolved with `Resolve-DnsName` and with the system resolver, never fell back. So a program
with its own DNS handling can use the DNS servers of the network card when the tailnet DNS fails.
We saw it once and did not reproduce it: run 2 captured no other query during the stop. We did not
identify the browser's mechanism. The gateway cannot block it, because the client has LAN access in
order to use the house resolver. On the client: have no LAN DNS servers on the network card (or none
other than the tailnet), or turn off "allow local network access" for the exit node. In the browser,
turn off its own secure DNS or built-in resolver. The DNS availability of the gateway itself is
tested: with AdGuard Home stopped, name lookups failed for about 40 s and no test name went to
another resolver.

**Clients need their own kill switch.** The gateway protects traffic that reaches `vpn-a`. When a
client is not connected to the tailnet, or turns the exit node off, its traffic leaves by its own
network. On Android the options "Always-on VPN" and "Block connections without VPN" cover this.

**Fingerprinting is out of the gateway's reach.** The gateway hides the home address, not the
device. We looked at countering fingerprinting on the gateway and found it not feasible:

- Browser fingerprinting (canvas, fonts, screen, user agent, extensions) runs in JavaScript inside
  HTTPS. Changing it would mean intercepting TLS, with our own certificate on every client, which
  breaks the end-to-end encryption the project protects.
- The TCP/IP stack fingerprint (TTL, window size, TCP options) shows the client's operating system.
  nftables can rewrite the TTL but not the window or the options, and a Linux TTL on a Windows stack
  is a rarer, easier-to-track combination than the original.
- The TLS handshake fingerprint (JA3, JA4) is set by the client and would only change behind a
  TLS-terminating proxy, which is interception again.

What the gateway does is DNS blocking. On 10 December vpn-b's AdGuard Home answered 0.0.0.0 for
FingerprintJS, ThreatMetrix and PerimeterX's main domain, while the anti-fraud services of iovation,
Sift, Forter, DataDome and SEON resolved; we keep those open because banks and shops use them to
check payments and sign-ins. The effective defence is on the client: a browser that makes these
traits uniform, such as Mullvad Browser, Tor Browser or Firefox with `privacy.resistFingerprinting`.

**Trust in Tailscale and Mullvad.** Tailscale's coordination server distributes the keys, including
those of the Mullvad exit nodes, and could add a node to the tailnet. Mullvad sees the destinations
of everything that leaves. We reduce what each learns about clients. We do not remove them from the
chain. Two further points: the add-on is beta, and the terms limit its use. Tailscale's limit the service
to personal or internal use, and Mullvad's forbid using it to offer a similar service. The gateway
serves only our own devices, but the terms do not describe one device that carries several clients.
We did not confirm whether Mullvad's terms apply to add-on users without their own Mullvad account,
and we record that as a risk.

**Other residuals.** The transit link is not encrypted, so the host sees it. The containers share
the host's kernel. **Node key expiry is disabled** on both nodes, so the gateway does not stop when a
key expires. The trade-off is that a stolen node key stays valid until it is revoked in the admin
console. In test 18 `vpn-b` opened 12 TLS frames to 199.165.136.101 (`log.tailscale.io`, Tailscale's
log server), in both runs, around the stop and start of `tailscaled`. We did not inspect their
content, and `tailscaled` runs with `--no-logs-no-support`.
