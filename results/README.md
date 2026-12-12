# Test results

Raw outputs are in [`outputs/`](outputs/) and screenshots in [`screenshots/`](screenshots/), named
`<date>_test<NN>_<topic>`. Scripts are in [`../tests/`](../tests/). The client is a Windows laptop
(`laptop`) or an Android phone (`phone`) using `vpn-a` as exit node. The Mullvad exit is
`pt-lis-wg-201`, 149.88.20.208. The versions and sizes the documentation quotes (Tailscale 1.104.7,
AdGuard Home v0.107.80, nftables 1.1.3, kernel 7.0.14-28-pve, filter lists, journal sizes, rule
counts) are in `outputs/2026-12-02_gateway-facts.txt`.

| # | Test | Result | Evidence |
|---|---|---|---|
| 1 | Exit address | Pass. Mullvad `pt-lis-wg-201`, Lisbon | `screenshots/2026-11-15_test01_*`, `2026-11-30_test03_mullvad-check.png` |
| 2 | Egress capture while browsing | Pass. 33 564 of 33 593 packets are WireGuard to Mullvad, the rest Tailscale transport | `outputs/2026-11-15_test02_*` |
| 3 | DNS and WebRTC leaks in the browser | Pass on the laptop: only Quad9 resolvers (confirmed by Quad9's own `on.quad9.net` answer, "yes.quad9.net", which only Quad9 returns), WebRTC shows only the Mullvad exit. Pass on the phone on mobile data (13 Dec): only Quad9 and the Mullvad exit | `outputs/2026-11-30_test03_*`, `outputs/2026-12-02_test03_*` |
| 4 | Tunnel failures (4 cases) | Pass. 0 packets to the test destinations, recovery 5 to 10 s | `outputs/2026-11-15_test04_*` |
| 5 | Boot | Pass after two fixes. Run 1 (15 Nov) found `gw-routing` starting before eth1 had its address (closed, no leak). Run 2 recovered in about 8 s: 110 of 112 requests returned HTTP 200, 0 packets to the page's addresses among 8 973. Run 3 (2 Dec, 17 475 frames) found the shutdown window: Debian's `nftables.service` flushed the ruleset on stop and one client SYN left `vpn-b` by `eth0`. Fixed with a systemd drop-in. Runs 4 and 5 after the fix: 0 leaked of 29 862 and 46 890 frames; 4 of 104 and 2 of 107 requests failed during the reboot. Rerun on 11 December with the Tailscale address set: 0 leaked of 656 052 frames, 3 of 106 requests failed (20:11:56 to 20:12:04, HTTP 200 again at 20:12:08), services active, exit still `pt-lis-wg-201`; `gw-sets restore` put the cached `ts_v4` back (109 dynamic entries on `vpn-a`, 107 on `vpn-b`) | `outputs/2026-11-15_test05_*`, `outputs/2026-12-02_test05_*`, `outputs/2026-12-11_test05_boot-ts-set.txt` |
| 6 | IPv6 | Pass. No IPv6 address. Client IPv6 fails in about 2 s (2 034 to 2 066 ms in test 18); the initial criterion was under 1 s | `screenshots/2026-11-15_test06_*`, `outputs/2026-11-30_test18_*`, `outputs/2026-12-02_test18_*` |
| 7 | DNS filtering | Pass. 126 of 126 turtlecute hosts blocked; 7 of 130 with the filter off. superadblocktest.com (482 host probes, laptop, no blocking extension, exit `pt-lis-wg-201`): 410 blocked, score 81, 72 reachable before the project's own list; 425 blocked, score 85, 57 reachable after it (11 December, DNS cache flushed). The 57 are left open on purpose because blocking them breaks sites or apps. The list was written from this test, so the rise is not an independent measure | `outputs/2026-11-15_test07_*`, `screenshots/2026-11-15_test07_*`, `outputs/2026-12-11_test07_superadblocktest.txt` |
| 8 | Essential services | Pass. 145 of 146 essential hostnames resolve. The one blocked, `dns.quad9.net`, is a DoH endpoint and the DoH list blocks it on purpose, so clients cannot bypass the filter with it | `outputs/2026-11-15_test08_*` |
| 9 | Filter bypass | Pass with a known limit: DoH by name, DoH to listed IPs, DoT and forced plain DNS all fail or are redirected; DoH by IP to an unlisted resolver works | `outputs/2026-11-15_test09_*` |
| 10 | Retention | Pass. Canary domains: 0 traces on disk, in the journal, after an AdGuard Home restart, after a container reboot and on the raw volume. `Storage=volatile`, 0 files in `/var/log/journal`, 0 query log files, swap 0 (repeated on 2 Dec) | `outputs/2026-11-15_test10_*`, `outputs/2026-12-02_test10_*`, `outputs/2026-12-02_gateway-facts.txt` |
| 11 | Latency under load, two clients | Single client: CAKE without a rate cap, `no-split-gso`, 47 ms under load (38 ms idle). Two clients, one 30 s run: 1 074 + 402 Mbit/s, phone at its Wi-Fi ceiling, ping 29 to 45 ms | `outputs/2026-11-15_test11_*`, `outputs/2026-11-30_test11_*` |
| 12 | Isolation from a client outside the LAN | Pass (13 Dec, phone on mobile data, vpn-a as exit node, LAN access off). Exit Mullvad; the home router, the Proxmox web interface, the transit address, SSH on vpn-a and the AdGuard Home interface did not answer; DNS went only through the gateway | |
| 14 | Bypass mark | Pass with a known limit. With the mark, TCP 22 and 8080 get no reply and UDP 53 is blocked; TCP 443 and TCP 80 connect (TCP 80 reaches LAN and Internet hosts); UDP 3478 gets no reply; UDP from source port 41641 cannot be tested from a second socket because `tailscaled` holds that port. That was the run before the address set: the mark opened the ports Tailscale's own traffic needs to any destination. Rerun on 11 December inside both containers with `ts_v4`: every marked case outside the set gets no connection (TCP 22, 80, 443 and 8080; UDP 53 and 3478 blocked at the socket), and the positive control still connects (marked TCP 443 to 192.200.0.101 and to the DERP relay 199.38.181.103, not to 1.1.1.1). What remains is UDP from port 41641. Setting the mark needs root inside the container | `outputs/2026-11-15_test14_*`, `outputs/2026-12-02_test14_*`, `outputs/2026-12-11_test14_bypass-mark-ts-set.txt` |
| 15 | MTU and load | Pass. MSS 1 240 in 20 of 20 opening segments on `vpn-a`'s `tailscale0`. Three 20 s downloads (timed on purpose): 866, 1 075 and 1 355 Mbit/s, median 1 075. CPU per container (cgroup, % of one core): `vpn-a` average 68 to 96, peak 110; `vpn-b` average 68 to 99, peak 114. Memory (cgroup, includes page cache): `vpn-a` 391 MB, `vpn-b` 642 MB. Host 24 threads, each container 2 vCPU and 1 GiB | `outputs/2026-11-15_test15_*`, `outputs/2026-12-02_test15_*` |
| 16 | Established flows across route changes | Pass. 0 packets to the test destinations while the exit node was removed mid-download | `outputs/2026-11-15_test16_*` |
| 17 | Mullvad exit failover | Pass. Lisbon blocked at 01:33:22: Madrid (`es-mad-wg-101`) at 01:34:17, 55 s. Block removed at 01:35:38, back on Lisbon at 01:36:26 (`GW_RETRY=60`). 0 leaked of 45 897 frames (after reclassifying with Tailscale's ARIN blocks, explained in the file) | `outputs/2026-11-15_test17_*`, `outputs/2026-12-02_test17_*` |
| 18 | Leak sweep | Pass. 15 of 15 probes with the tunnel up and down. First run (30 Nov): 0 leaked of 9 446 frames. Run with a positive control (2 Dec): 3 frames let out on purpose were classified as leaks (3 of 3), then 0 leaked of 20 248 frames. `tailscaled` stopped on `vpn-b` for 55 s, traffic back through `pt-lis-wg-201` 2 s after it started. Rerun on 11 December with the address sets (no positive control in that run): 15 of 15 probes with the tunnel up and down, 0 leaked of 10 225 frames, 93 DERP relays in the map | `outputs/2026-11-30_test18_*`, `outputs/2026-12-02_test18_*`, `outputs/2026-12-11_test18_leak-sweep-ts-set.txt` |
| 19 | QUIC per service | Laptop browser: 0 datagrams too big. Phone, 10 minutes: Google 23 182 server packets and 0 too big; ByteDance (TikTok) 3 669 and 335 too big | `outputs/2026-11-30_test19_*` |
| 20 | Gateway vs Mullvad node vs no VPN | Medians over three rounds: gateway 1 371 Mbit/s (542 to 1 402) and 29 ms; Mullvad node on the laptop 718 Mbit/s (561 to 739) and 28 ms; no VPN 1 970 Mbit/s (1 933 to 1 973) and 4 ms. The gateway was faster in two of the three rounds | `outputs/2026-11-30_test20_*` |
| 21 | AdGuard Home stopped on `vpn-b`, then `vpn-a` crashed (`pct stop`) | Pass on run 2 (14 Dec). AdGuard Home stopped 20:31:25 to 20:32:05: the client's name lookups failed from 20:31:26 to 20:32:05 (about 40 s) and the exit stayed Mullvad (149.88.20.208). `vpn-a` stopped 20:32:46, started 20:33:07: no Internet from 20:32:46 to 20:33:13 (about 27 s, 6 rounds without an exit address); DNS kept working, because the client reaches `vpn-b`'s DNS directly over the tailnet, not through `vpn-a`. 0 rounds with the home address. Positive control (a test name sent with `nslookup` to the house resolver 192.168.1.215) seen once; test names seen on the bridge besides it: 0. Classifier: 0 leaked of 196 581 frames from both containers. Services active again on both containers at the end. Run 1 does not count: its positive control used `Resolve-DnsName -Server`, which follows Tailscale's NRPT rule and never reached the house resolver (same timings otherwise: DNS failed about 43 s, no Internet about 32 s, 0 leaked of 125 595 frames). Its client DNS capture held one query, A and AAAA for a site visited in Microsoft Edge, sent in clear to the house resolver at 20:25:45 while AdGuard Home was stopped (see the threat model, residual risks). The name is withheld | `outputs/2026-12-10_test21_service-failures-run2.txt`, `outputs/2026-12-10_test21_service-failures-run1.txt`, `outputs/2026-12-10_test21_run1-clear-query.txt` |

Test 13 (limiting the exit node to the team with a tailnet policy) was dropped from the scope.

`install/gw-check.sh` is a health check, not a numbered test. On 11 December, after the logins, the full
check on the Proxmox host gave 17 passed, 0 warnings and 0 failed (`outputs/2026-12-11_gw-check.txt`).
On 12 December, with the block list profiles, it gave 18 passed: it prints the recorded profile and
checks that the DoH list blocks `dns.google` (`outputs/2026-12-12_gw-check.txt`). gw-check counts
`doh_v4` in nftables intervals: the 56 static addresses are stored as 39 intervals, because
neighbouring addresses merge.

## Block list profiles

Tests 1 to 21 ran with the `normal` lists. On 12 December we checked the five profiles and the
upstream choices before the reference gateway moved to `heavy`:

| Check | Result | Evidence |
|---|---|---|
| Every profile with every upstream written by `gw-dns-profile` to a copy of the configuration and checked with `AdGuardHome --check-config` | 100 of 100 valid; an unknown profile, OpenDNS and `mullvad-tunnel` with another provider are refused and leave the file unchanged | `outputs/2026-12-12_dns-profiles-check.txt` |
| AdGuard Home memory on `vpn-b` (1024 MB) | `normal` 211 MB, peak 444 MB at the daily update; `heavy` 473 MB after loading, 694 MB during a forced update of every list, container peak 703 MB, no OOM kill | `outputs/2026-12-12_dns-profiles-memory-timing.txt` |
| Lookup time of 248 common names with an empty cache | `heavy` mean 81 ms, median 87; `normal` mean 79 ms, median 88; cached 0 to 1 ms with both | `outputs/2026-12-12_dns-profiles-memory-timing.txt` |
| Test 7 on `heavy`: the 126 turtlecute hosts | 126 of 126 blocked, as with `normal` | `outputs/2026-12-12_test07_turtlecute-heavy.txt` |
| Upstreams over DoH through the Mullvad exit | Cloudflare 58 to 60 ms, Control D and CleanBrowsing 74 to 79 ms, Quad9, AdGuard, Google and Mullvad 91 to 97 ms. Plain DNS to 10.64.0.1, 194.242.2.4 and 9.9.9.9 all answer in 52 ms and resolve `doubleclick.net`: Mullvad answers port 53 itself | `outputs/2026-12-12_dns-upstreams.txt` |

## Notes on method

- Captures are taken on the Proxmox bridge, outside both containers, and select frames by the
  containers' MAC addresses, so IPv6, ARP and LAN traffic are counted too.
- One leak criterion. Every frame both containers put on the bridge is classified. Only encrypted
  tunnel traffic, Tailscale coordination (control, log and DERP servers, recognised by address,
  ARIN block registered to Tailscale Inc. or TLS server name) and LAN housekeeping are allowed.
  Everything else is a leak and fails the test. An empty capture fails too. Tests 5, 17, 18 and 21
  use it (2, 10 and 11 December runs). Tests 4 and 16 (15 November) counted packets to the test destinations.
- The tests can fail. Test 18 has a positive control: three UDP frames deliberately allowed out of
  `vpn-a` to the LAN gateway must be classified as leaks (3 of 3). Test 21 has one too: a test name
  sent on purpose to the house resolver with `nslookup` must show up in the client DNS capture. The CI kill-switch test gives
  every case a listener, so a connection succeeds when the firewall does not block it, and ends
  with a negative control that removes the rules and requires the blocked cases to get through.
- Comparisons of throughput (tests 11 and 20) alternate the setups over three rounds, so a change
  in the line during the run does not favour one of them. Test 11's latency figures are one run
  per queue setting, and its two-client run is a single 30 s run.
- Limits: apart from the test 12 session on mobile data, all clients were on the home network, some
  tests are single runs, and measurements against public servers (proof.ovh.net, bash.ws) vary.
- Discarded runs. Test 18's first classifier regex matched no frame (its probes, identical, all
  passed). Test 19's first packet-size counter was inflated by UDP GRO, which merges datagrams
  before nftables sees them. Test 20's first DNS metric timed a third-party authoritative server
  instead of the path. On 2 December, a test 18 run was discarded because its capture file was not
  overwritten, so the classification was not of that run. Every capture now starts by deleting its
  file, and `tcpdump` runs with `-Z root`.
- Test 21 run 1 does not count: its positive control never reached the house resolver, because
  `Resolve-DnsName -Server` follows Tailscale's NRPT rule on Windows. The run is kept because its
  DNS capture caught one clear query from the browser. Run 2 sends the control with `nslookup`.
- Kept as evidence: test 5 run 1 (the `gw-routing` start order) and run 3 (the shutdown window).
  Both found defects that were then fixed.
