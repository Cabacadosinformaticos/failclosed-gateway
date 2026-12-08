# Design decisions

Each entry gives the context, what we decided and what it costs. The numbers come from our
[test results](../results/README.md). The structure they apply to is in the
[architecture](architecture.md).

## 1. Two containers instead of one

**Context.** One node cannot offer an exit node and use another at the same time: the Tailscale
client refuses that combination (the check is `checkExitNodePrefsLocked` in its source). The
client-facing side also should not hold the Mullvad identity.

**Decision.** `vpn-a` offers the exit node and `vpn-b` uses the Mullvad exit node. They share a
private transit link. Each has its own firewall that drops by default.

**Consequences.** A flaw on `vpn-a` meets a second firewall and no Mullvad credentials. Each node
has one job and one routing table. The cost is a second kill switch to keep correct, an unencrypted
hop on the host bridge and two WireGuard tunnels in series (MTU 1280). The measured price is small:
1 371 Mbit/s and 29 ms through the gateway, against 718 Mbit/s and 28 ms for the Mullvad node used
directly on the laptop (test 20).

## 2. The Tailscale Mullvad add-on as egress

**Context.** `vpn-b` needs a Mullvad exit. A standalone account with a WireGuard configuration is
the alternative (see [VPN providers](vpn-providers.md)). Whether the add-on carries traffic that a
node forwards for others is not documented.

**Decision.** We use the add-on and tested the forwarding first.

**Consequences.** Cloudflare's trace showed 149.88.20.208 for traffic forwarded from `vpn-a`, so it
works. Tailscale manages the keys. We can choose only the Mullvad nodes the add-on offers, and it
gives us one Lisbon node. The add-on is beta.

## 3. Policy routing with a blackhole fallback

**Context.** If `vpn-a` loses its route to `vpn-b`, a packet falls back to the main table and
leaves by `eth0`.

**Decision.** [`gw-routing`](../gateway/ct-310-vpn-a/usr/local/sbin/gw-routing) puts a blackhole
default in table 100 first, then rules 5280 and 5281 (LAN and transit stay in the main table) and
5300 (everything else to table 100), then the route via 10.99.0.2. A sysctl ignores routes on links
that are down.

**Consequences.** Without the transit route, traffic is dropped and connections fail at
once (test 4d). The script has to wait for `eth1`: test 5 caught it running too early,
so it now waits up to 60 s and the unit restarts on failure.

## 4. Established-flow rules qualified by interface pair

**Context.** A generic `ct state established accept` at the top of a chain also accepts a live flow
whose route changed. If the exit node vanished, its packets would follow the main table to `eth0`.

**Decision.** Established packets are accepted only between the allowed pairs: `tailscale0` and
`eth1` on `vpn-a`, `eth1` from 10.99.0.1 and `tailscale0` on `vpn-b`. In `output`, only replies to
administration and ICMP on `eth0`.

**Consequences.** A rerouted flow is dropped. Test 16 removed the exit node mid-download and
restarted `gw-routing`: 0 packets outside the tunnel, and the download resumed afterwards. A new
interface pair must be added to the rules by hand.

## 5. `destroy table` instead of `flush ruleset`

**Context.** `flush ruleset` also deletes the tables that `tailscaled` creates through iptables-nft
(`ts-input`, `ts-forward`, `ts-postrouting`). After a reload, `vpn-a` ran without them.

**Decision.** Both files `destroy table inet gw` and `destroy table ip gw_nat`, nothing else. Our
NAT table has its own name instead of sharing `ip nat`.

**Consequences.** `systemctl reload nftables` keeps Tailscale's 13 rules. A packet must be accepted
by every base chain, so our drop policy still holds.

## 6. IPv6 rejected in a prerouting chain

**Context.** `vpn-a` has no IPv6 default route. The kernel then drops client IPv6 before the forward
hook and answers "no route", a soft error. Android retried the SYN after 1, 2, 4 and 8 s.

**Decision.** A `prerouting` chain answers client IPv6 to non-tailnet addresses with a TCP reset or
ICMPv6 admin-prohibited. The forward chain repeats the rule.

**Consequences.** Client IPv6 fails in about 2 s (test 18) and no address is visible (test 6). This
was not the cause of the stalls we chased at the time. They went on until we rejected QUIC.

## 7. Client QUIC rejected

**Context.** The client side carries 1 280-byte packets. A QUIC server that sends larger datagrams
and ignores ICMP "fragmentation needed" loses them, and the video stalls. With QUIC allowed, `vpn-a`
sent 164 such errors in 3 minutes.

**Decision.** UDP 443 from clients is rejected with port unreachable, so apps fall back to TCP at
once. We did not raise the tunnel MTU, since 1280 is Tailscale's safe value for unknown networks.

**Consequences.** The stalls ended. Measured per service on the phone (test 19): Google, 23 182
server packets, 0 too big; TikTok's CDN, 335 too big. There is no HTTP/3 through the gateway, and no
DoH over HTTP/3 to unlisted resolvers.

## 8. CAKE unlimited with `no-split-gso`

**Context.** We first planned an HTB cap of 1 Gbit/s per client. The capacity of the gateway varies
with the Mullvad path (about 300 to 1 250 Mbit/s in our first runs), so a fixed rate either wastes
capacity or never acts. CAKE's default also splits Tailscale's large GSO segments.

**Decision.** `cake unlimited nat dual-srchost` on `eth1`, `dual-dsthost` on `tailscale0`, with
`no-split-gso` and a 32 MB memory limit.

**Consequences.** Throughput matches fq_codel (634 to 1 256 Mbit/s with `no-split-gso`, against 199
to 397 without). A fixed rate of 550 Mbit/s cut latency under load from 47 to 38 ms but held
throughput to 383 to 420 Mbit/s, so we dropped it. With two clients no queue formed at `vpn-a`, so
CAKE had nothing to share.

## 9. AdGuard parallel upstreams and optimistic cache

**Context.** The log showed 48 "exchange failed ... unexpected EOF" errors to Quad9 DoH, from stale
HTTP/2 connections, and the Tailscale app reported DNS as failing.

**Decision.** `upstream_mode: parallel`, `upstream_timeout: 4s` (was 10 s) and `cache_optimistic: true`.
The configuration is in the [AdGuard example](../gateway/ct-311-vpn-b/opt/AdGuardHome/AdGuardHome.yaml.example).

**Consequences.** One bad upstream no longer holds a client. Each query goes to two upstreams, both
Quad9. The cache may answer from expired entries (30 s TTL, up to 12 h old) while it refreshes.

## 10. Quad9 over DoH, by IP, as upstream

**Context.** `vpn-b` has no way out before the tunnel exists, so the upstream cannot depend on a name
lookup.

**Decision.** `https://9.9.9.9/dns-query` and `https://149.112.112.112/dns-query`, with 9.9.9.9 as
bootstrap. The queries leave through `tailscale0`.

**Consequences.** Quad9 sees the Mullvad address, not ours. The home line sees no DNS. The same
addresses are on the client block list, so clients cannot use them directly, while `vpn-b` can.

## 11. Volatile journal and log filter drop-ins

**Context.** Client activity reached the journal by side doors: 48 AdGuard lines with the question
name and 71 `tailscaled` lines with destination addresses.

**Decision.** `Storage=volatile`, 32 MB, in both containers. `LogFilterPatterns=~question=` for
AdGuard Home and `~open-conn-track` for `tailscaled`. No swap. Tailscale runs with
`--no-logs-no-support`.

**Consequences.** 0 such lines remained, and canary domains left 0 traces on disk, in the journal or
on the raw volume, also after a reboot (test 10). Debugging a client problem has no history.

## 12. Weekly TRIM from the host

**Context.** `fstrim` cannot run inside an unprivileged container.

**Decision.** [`gw-fstrim.timer`](../gateway/host/etc/systemd/system/gw-fstrim.timer) runs
`pct fstrim` on both containers every Sunday at 04:30, with up to 15 minutes of random delay.

**Consequences.** Freed blocks return to the thin volume. TRIM is not secure erase. The privacy
measure is writing nothing, as entry 11 does.

## 13. No backups of the containers

**Context.** Each container holds configuration, filter lists and the Tailscale node state.

**Decision.** The nightly backup job excludes CT 310 and CT 311. The configuration lives in this
repository.

**Consequences.** A backup would copy node keys and AdGuard's session store off the host. Rebuilding
means new containers, a login for each node and the files from `gateway/`.

## 14. Exit failover: Lisbon, Madrid, Barcelona, Bordeaux

**Context.** Tailscale offers one Lisbon node, and a Mullvad node can be probed only by switching to it.

**Decision.** [`gw-exitwatch`](../gateway/ct-311-vpn-b/usr/local/sbin/gw-exitwatch) pings 9.9.9.9,
149.112.112.112 and 1.1.1.1 through the tunnel every 10 s. After 3 failures it tries the next node in
that order. While on a fallback, it tries Lisbon every 15 min and returns if Lisbon carries traffic
within 20 s.

**Consequences.** Test 17 blocked Lisbon: Madrid after 56 s, Lisbon again when unblocked, 0 packets
outside the tunnel. While Lisbon is down, each trial costs about 25 s of outage every 15 min. The
firewall keeps dropping during every switch.
