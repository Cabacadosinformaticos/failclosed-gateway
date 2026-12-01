# Test results

Raw outputs are in [`outputs/`](outputs/) and screenshots in [`screenshots/`](screenshots/), named
`<date>_test<NN>_<topic>`. Scripts are in [`../tests/`](../tests/). The client is a Windows laptop
(`laptop`) or an Android phone (`phone`) using `vpn-a` as exit node. The Mullvad exit is
`pt-lis-wg-201`, 149.88.20.208.

| # | Test | Result | Evidence |
|---|---|---|---|
| 1 | Exit address | Pass. Mullvad `pt-lis-wg-201`, Lisbon | `screenshots/2026-11-15_test01_*`, `2026-11-30_test03_mullvad-check.png` |
| 2 | Egress capture while browsing | Pass. 33 564 of 33 593 frames are WireGuard to Mullvad, the rest Tailscale transport | `outputs/2026-11-15_test02_*` |
| 3 | DNS and WebRTC leaks in the browser | Pass on the laptop: only Quad9 resolvers, WebRTC shows only the Mullvad exit. Phone run pending | `outputs/2026-11-30_test03_*` |
| 4 | Tunnel failures (4 cases) | Pass. 0 plain packets, recovery 5 to 10 s | `outputs/2026-11-15_test04_*` |
| 5 | Boot | Pass after a fix: run 1 found `gw-routing` starting before eth1 had its address (closed, no leak); run 2 recovered in 8 s, 0 leaked of 8 973 frames | `outputs/2026-11-15_test05_*` |
| 6 | IPv6 | Pass. No IPv6 address, client IPv6 fails at once | `screenshots/2026-11-15_test06_*` |
| 7 | DNS filtering | Pass. 126 of 126 turtlecute hosts blocked; 7 of 130 with the filter off | `outputs/2026-11-15_test07_*`, `screenshots/2026-11-15_test07_*` |
| 8 | Essential services | Pass. 0 of 145 essential hosts blocked | `outputs/2026-11-15_test08_*` |
| 9 | Filter bypass | Pass with a known limit: DoH by name, DoH to listed IPs, DoT and forced plain DNS all fail or are redirected; DoH by IP to an unlisted resolver works | `outputs/2026-11-15_test09_*` |
| 10 | Retention | Pass. Canary domains: 0 traces on disk, in the journal or on the raw volume, also after reboot | `outputs/2026-11-15_test10_*` |
| 11 | Latency under load, two clients | Single client: CAKE without a rate cap, `no-split-gso`, 47 ms under load. Two clients: 1 074 + 402 Mbit/s, phone at its Wi-Fi ceiling, ping 29 to 45 ms | `outputs/2026-11-15_test11_*`, `outputs/2026-11-30_test11_*` |
| 12 | Isolation from a client outside the LAN | PENDING (phone on mobile data) | |
| 14 | Bypass mark | Pass with a known limit: a marked socket reaches only TCP 443, the port Tailscale's control plane needs | `outputs/2026-11-15_test14_*` |
| 15 | MTU and throughput | Pass. MSS clamped to 1 240, up to 1 290 Mbit/s after enabling UDP GRO forwarding | `outputs/2026-11-15_test15_*` |
| 16 | Established flows across route changes | Pass. 0 packets outside the tunnel while the exit node was removed mid-download | `outputs/2026-11-15_test16_*` |
| 17 | Mullvad exit failover | Pass. Lisbon blocked: Madrid after 56 s; back to Lisbon when unblocked; 0 packets outside the tunnel | `outputs/2026-11-15_test17_*` |
| 18 | Leak sweep | Pass. 15 of 15 probes with the tunnel up and down, 0 leaked of 9 446 frames | `outputs/2026-11-30_test18_*` |
| 19 | QUIC per service | Laptop browser: 0 datagrams too big. Phone: Google 0, ByteDance (TikTok) 335 too big | `outputs/2026-11-30_test19_*` |
| 20 | Gateway vs Mullvad node vs no VPN | Gateway 1 371 Mbit/s and 29 ms median; Mullvad node on the laptop 718 Mbit/s and 28 ms; no VPN 1 970 Mbit/s and 4 ms | `outputs/2026-11-30_test20_*` |

Test 13 (limiting the exit node to the team with a tailnet policy) was dropped from the scope.

## Notes on method

- Captures are taken on the Proxmox bridge, outside both containers, and select frames by the
  containers' MAC addresses, so IPv6, ARP and LAN traffic are counted too.
- Comparisons interleave the setups over several rounds, so a change in the line during the run
  does not favour one of them.
- Three runs were discarded and repeated: test 18's first classifier regex matched no frame (its
  probes, identical, all passed); test 19's first packet-size counter was inflated by UDP GRO,
  which merges datagrams before nftables sees them; test 20's first DNS metric timed a third-party
  authoritative server instead of the path.
