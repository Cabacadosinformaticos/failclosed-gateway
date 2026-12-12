# Design decisions

Each entry gives the context, what we decided and what it costs. The numbers come from our
[test results](../results/README.md). The structure they apply to is in the
[architecture](architecture.md).

## 1. Two containers instead of one

**Context.** One node cannot offer an exit node and use another at the same time: the Tailscale
client refuses that combination (the check is `checkExitNodePrefsLocked` in its source). The
client-facing side also should not hold the node key that Tailscale ties to the Mullvad add-on.

**Decision.** `vpn-a` offers the exit node and `vpn-b` uses the Mullvad exit node. They share a
private transit link. Each has its own firewall that drops by default.

**Consequences.** A flaw on `vpn-a` meets a second firewall and no node key of `vpn-b`. Each node
has one job and one routing table. The cost is a second kill switch to keep correct, an unencrypted
hop on the host bridge and two WireGuard tunnels in series (MTU 1280). We did not measure a one-container
design. Test 20 compares the gateway with the Mullvad node used directly on the laptop: 1 371 against
718 Mbit/s (median over three rounds) and 29 against 28 ms.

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

**Consequences.** Client IPv6 fails in about 2 s (2 034 to 2 066 ms in test 18; the initial criterion
was under 1 s) and no address is visible (test 6). This
was not the cause of the stalls we chased at the time. They went on until we rejected QUIC.

## 7. Client QUIC rejected

**Context.** The client side carries 1 280-byte packets. A QUIC server that sends larger datagrams
and ignores ICMP "fragmentation needed" loses them, and the video pauses. In test 19, with QUIC
allowed for 10 minutes, ByteDance's CDN sent 335 datagrams too big for the tunnel.

**Decision.** UDP 443 from clients is rejected with port unreachable, so apps fall back to TCP at
once. We did not raise the tunnel MTU, since 1280 is Tailscale's safe value for unknown networks.

**Consequences.** The pauses stopped. Measured per service on the phone (test 19): Google, 23 182
server packets, 0 too big; ByteDance's CDN (TikTok), 335 of 3 669 too big. There is no HTTP/3 through the gateway, and no
DoH over HTTP/3 to unlisted resolvers.

## 8. CAKE unlimited with `no-split-gso`

**Context.** We first planned an HTB cap of 1 Gbit/s per client. With the default queue, the
throughput through the Mullvad path ranged from 323 to 1 287 Mbit/s in test 11, so a fixed rate
either wastes capacity or never acts. CAKE's default also splits Tailscale's large GSO segments.

**Decision.** `cake unlimited nat dual-srchost` on `eth1`, `dual-dsthost` on `tailscale0`, with
`no-split-gso` and a 32 MB memory limit.

**Consequences.** Throughput is in the range of fq_codel (634 to 1 256 Mbit/s with `no-split-gso`,
against 199 to 397 with split GSO). A fixed rate of 550 Mbit/s cut latency under load from 47 to
38 ms, but we measured it only with split GSO (383 to 420 Mbit/s), so the effect of the cap is not
isolated from the effect of the split. We chose not to fix a rate. We did not collect `tc`
statistics, so we do not know whether CAKE acted with two clients, and fairness under contention is
unproven. CAKE is kept for per-client sharing when a queue forms, not because we showed it acting.

## 9. AdGuard parallel upstreams and optimistic cache

**Context.** The AdGuard Home log showed "exchange failed ... unexpected EOF" errors to Quad9 DoH,
from stale HTTP/2 connections, and the Tailscale app reported DNS as failing.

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

**Context.** Client activity reached the journal by side doors: AdGuard Home lines with the
question name and `tailscaled` lines with destination addresses.

**Decision.** `Storage=volatile`, 32 MB, in both containers. `LogFilterPatterns=~question=` for
AdGuard Home and `~open-conn-track` for `tailscaled`. No swap. Tailscale runs with
`--no-logs-no-support`.

**Consequences.** Both filters are in force on 2 December, and canary domains left 0 traces on disk,
in the journal or on the raw volume, also after a reboot (test 10). The journal in RAM is 4.0 MB on
`vpn-a` and 6.7 MB on `vpn-b`. Debugging a client problem has no history.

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

**Consequences.** Test 17 blocked Lisbon: Madrid after 55 s, Lisbon again when unblocked, 0 leaked
of 45 897 frames. While Lisbon is down, each trial return interrupts the client (about 29 s in
test 17, with the retry set to 60 s) every 15 min. The firewall keeps dropping during every switch.

## 15. Keep the ruleset on shutdown

**Context.** Debian's `nftables.service` runs `nft flush ruleset` on stop. During shutdown `vpn-b`
therefore had forwarding on and no firewall for a moment: run 3 of test 5 (2 December) captured one
client SYN leaving by `eth0` in that window.

**Decision.** A systemd drop-in
([`10-keep-rules.conf`](../gateway/common/etc/systemd/system/nftables.service.d/10-keep-rules.conf))
sets an empty `ExecStop`, so the rules stay loaded until the container is gone. `tailscaled` and
`gw-routing` also require `nftables.service`, so nothing forwards before the firewall is loaded.

**Consequences.** Runs 4 and 5 captured every frame of both containers: 0 leaked of 29 862 and 46 890
frames. A manual `systemctl stop nftables` no longer flushes the rules.

## 16. Tailscale's mark opens only the Tailscale addresses

**Context.** Tailscale marks its own transport packets with 0x80000, and the output rules on `eth0`
let marked packets out on TCP 80 and 443, UDP 3478 and UDP from port 41641. Test 14 on 2 December
showed the cost: marked TCP 443 and 80 to 1.1.1.1 connected, so a process that can set the mark
could reach any Internet address on those ports from the home address.

**Decision.** TCP 80 and 443 and UDP 3478 with the mark need a destination in the nftables set
`ts_v4` in both containers: Tailscale's control block 192.200.0.0/24, its log block
199.165.136.0/24 and the DERP relays from `tailscale debug derp-map` (93 relays on 11 December).
`gw-ts-update.timer` refreshes the relays every hour, `gw-sets` caches them in `/var/lib/gw` and a
drop-in of `nftables.service` restores them on every load. UDP from port 41641 stays open.

**Consequences.** On 11 December every marked case got no connection, while marked TCP 443 to
192.200.0.101 and to a DERP relay still connected (test 14). A stale set loses a relay or the
control connection and never lets traffic through. Peer endpoints are dynamic, so the source-port
rule cannot be narrowed: a process that binds UDP 41641 (`tailscaled` holds it) and sets the mark
still leaves the tunnel. Reruns after deployment: test 18 0 leaked of 10 225 frames, test 5 0 leaked
of 656 052 frames, with the sets restored from the cache at boot.

## 17. DoH by IP: a curated list, HaGeZi's list as an option

**Context.** The set of DoH resolver addresses held 18 entries typed by hand, and test 9 got HTTP 200
from AliDNS (223.5.5.5), which was not in it. HaGeZi publishes a DoH IP list (1 480 IPv4 addresses
on 11 December), but a list that a third party edits can also block a site that shares an address.

**Decision.** The default mode, `static`, is a curated list of 56 resolver addresses in the
ruleset file, each also in HaGeZi's list or in a /24 owned by the provider. The optional `hagezi`
mode adds the download, refreshed daily by `gw-doh-update.timer`. `gw-sets` applies it only with
500 to 20 000 valid IPv4 entries and none in a private range, in one nft transaction, keeps the
previous list when the download fails, and removes the addresses in `doh-allow.txt`. The installer
asks which mode (`--doh-list static|hagezi`). The gateway runs `static`.

**Consequences.** A resolver at an address that no list knows still passes in both modes, and the
`hagezi` mode carries the false-positive risk. The 11 December check from the laptop rejected
CleanBrowsing (185.228.168.9, new in the list) and 1.1.1.1. The `hagezi` mode is covered by CI with
fixtures, not by a measurement on the reference gateway.

## 18. The project's own AdGuard Home list

**Context.** The four block rules lived in `user_rules`. superadblocktest.com (482 host probes)
let 72 through on 11 December, among them Taboola, Quantcast, PostHog, Lotame, mobile attribution
and video ad hosts that the four lists miss.

**Decision.** A local file, `userfilters/gw-extra.txt`, loaded as the fifth filter, with 17 rules:
the four earlier ones plus 13 for Taboola, Magnite, Connatix, Quantcast, Lotame, the PostHog
collectors, `udc.yahoo.com`, `analytics.twitter.com`, `analytics.pinterest.com`,
`app.appsflyer.com` and `app.adjust.com`. The AdGuard DNS filter allows five of these hosts with
`@@` rules after breakage reports, so four rules carry `$important`. `user_rules` keeps only the
exceptions (six since the block list profiles). The 57 hosts still reachable (consent banners, affiliate redirects, Google Tag
Manager, Facebook and Instagram graph hosts, YouTube playback hosts and others) stay open because
blocking them breaks sites or apps.

**Consequences.** superadblocktest.com: 410 of 482 blocked (score 81) before the list, 425 (score
85) after it. The list was written from that test's result, so the rise shows that it closes what
the test found and is not an independent measure. AdGuard Home keeps a copy of a local list in
`data/filters/5.txt`: after editing the file, delete the copy and restart AdGuard Home to load it.

## 19. Block list profiles and upstream chosen at install

**Context.** One set of lists does not fit every network. The lists tested here block little that
people use, but threat feeds such as HaGeZi TIF full, phishing and malware URL lists, Windows
telemetry and dynamic DNS names add protection at the cost of memory and an odd false positive.
The upstream is a trust choice too: Quad9 filters malware, other resolvers filter ads or adult
content, or nothing.

**Decision.** `gw-dns-profile` on `vpn-b` writes one of five profiles (`none`, `minimal`, `normal`,
`heavy`, `extreme`) and one of 20 upstreams into `AdGuardHome.yaml`. The installer asks for both,
shows what each profile contains and its risks, and defaults to `normal` and `quad9`. Each list
keeps a fixed id, so a cached copy always belongs to the same URL. The DoH list is in every profile
because it keeps clients on the gateway's DNS. Every upstream is reached by address. OpenDNS is left
out: its DoH needs the name `doh.opendns.com`, which the DoH list blocks.

**Consequences.** 100 of 100 profile and upstream combinations pass AdGuard Home's config check.
`heavy` uses about 470 MB and peaked at 703 MB in the container during a forced update, so the
installer gives `vpn-b` 1536 MB for `heavy` and `extreme` as a margin; the reference gateway runs
`heavy` in 1024 MB. Lookups take the same time with `normal` and `heavy` (79 and 81 ms mean, empty
cache); the time is the trip through the exit. Inside the Mullvad tunnel every plain DNS query is
answered by Mullvad's own resolver, whatever address it was sent to, so the Mullvad filtering
options must use DoH. The choice can be changed later with `gw-dns-profile apply`.
