# Testing methodology

This page explains how we test the gateway and how to repeat each test. The results are in
[`results/README.md`](../results/README.md), the scripts in [`tests/`](../tests/). The test numbers
follow our original test plan. There is no test 13: that entry was dropped from the plan.

## Principles

**Black box from a real client.** The client is the laptop (Windows) or the phone (Android), with
`vpn-a` selected as exit node and nothing else installed. We test what a user would see.

**Captures outside the containers.** A capture inside a container shows what its network stack
reports. We run `tcpdump` on the Proxmox host, on the bridge `vmbr0`, so we see what leaves the
containers. Test 18 selects frames by the MAC addresses of `vpn-a` and `vpn-b`, so IPv6, ARP and LAN
traffic count too. The other captures filter by the containers' addresses. A leak is any frame that
is not WireGuard to Mullvad, Tailscale coordination or transport, or a reply to administration.

**Failure injection.** We break the chain on purpose and watch the bridge:

| Failure | How we cause it | Tests |
|---|---|---|
| `tailscaled` stopped | `systemctl stop tailscaled` on `vpn-b` | 4a, 18 |
| Exit node removed | `tailscale set --exit-node=` on `vpn-b`, with `gw-exitwatch` paused through `/run/gw-exitwatch.pause` | 4b, 16 |
| Tailscale transport blocked | `drop` rules for UDP source port 41641 and TCP 443 on `eth0` of `vpn-b` | 4c |
| Mullvad endpoint blocked | `nft insert rule` dropping packets to the Lisbon WireGuard address | 17 |
| Transit link down | `ip link set eth1 down` on `vpn-a` | 4d |
| Route change under a live flow | restart `gw-routing`, remove the exit node mid-download | 16 |
| Reboot | `pct reboot` of both containers during a run | 5 |

**Canary domains.** For retention (test 10) we query three unique names built from a timestamp, so
no earlier run can match. We then search the files, the journal and the raw logical volume of
`vpn-b` after the queries, after a service restart and after a container reboot.

**Interleaved rounds.** When we compare setups (tests 11 and 20), we alternate them over several
rounds instead of running one setup after another. A change in the line then does not favour any of
them. Test 20 uses three rounds.

**Limits of test 4.** It sends its traffic from `vpn-a` itself. That exercises table 100 and
everything on `vpn-b`, but not the forward chain of `vpn-a`. Tests 5, 16, 17 and 18 send from a real
client and cover that chain.

## Running the scripts

The scripts that start on the client reach the Proxmox host over SSH. Set `PVE_HOST` (user and
address of the host, default `root@192.168.1.176`) and `PVE_KEY` (the SSH key, default
`~/.ssh/id_ed25519`) in the environment before running them. Test 18 also
has `MACS`, the two container MAC addresses. Test 10 has `LV`, the raw volume of `vpn-b`. Test 20 has
`HOSTS`, the file
[`2026-11-15_test07_turtlecute-hosts.txt`](../results/outputs/2026-11-15_test07_turtlecute-hosts.txt).
Redirect each script's output to a file to keep it.

| Test | Where | Command |
|---|---|---|
| 4 | Proxmox host, root | `bash tests/test04-tunnel-failures.sh` |
| 5 | client, Git Bash | `bash tests/test05-boot.sh` (reboots both containers 8 s into a 150 s run) |
| 10 | Proxmox host, root | `bash tests/test10-retention.sh` |
| 11, latency | client, Git Bash | `bash tests/test11-latency-under-load.sh <label>`, once per queue setup |
| 11, two clients | laptop, Python | `python tests/test11-two-clients.py <laptop-address> <phone-address>` |
| 14 | inside `vpn-b`, root | `python3 tests/test14-bypass-mark.py` |
| 16 | client, Git Bash | `bash tests/test16-established-flow.sh` |
| 17 | client, Git Bash | `bash tests/test17-exit-failover.sh` |
| 18 | client, Git Bash | `bash tests/test18-leak-sweep.sh` (it copies `test18-classify.py` to the host and runs `test18-probes.py`) |
| 19 | client, Git Bash | `test19-quic-services.sh start <client-address>`, then `open`, use the services, `close`, `report` |
| 20 | client, Git Bash | `bash tests/test20-comparison.sh` (calls `test20-measure.py` and `test20-reference.py`, restores `vpn-a` as exit node) |

Tests 1, 2, 3, 6, 7, 8 and 9 have no script. We run them by hand with browser leak pages
(am.i.mullvad.net, ipleak.net, browserleaks.com, test-ipv6.com, adblock.turtlecute.org), `dig`
against AdGuard Home, `curl` and a capture on `vmbr0`.

The latency script measures whatever queue `vpn-a` has at that moment, so we change it with `tc`
between runs. Test 19 removes the QUIC reject during the run and reloads `nftables.conf` after it.
Test 17 runs `gw-exitwatch` with a 60 s retry through a temporary drop-in and removes it at the end.

## Acceptance criteria

| Test | Pass when | Result |
|---|---|---|
| 1 Exit address | IP check sites show a Mullvad address and never the home address | Pass, `pt-lis-wg-201` |
| 2 Egress capture | Every captured frame is WireGuard to Mullvad or Tailscale transport | 33 564 of 33 593 frames WireGuard, the rest transport |
| 3 DNS and WebRTC leaks | Only Quad9 resolvers answer, WebRTC shows only the exit | Pass on the laptop, phone pending |
| 4 Tunnel failures | 0 plain packets in each of 4 cases, recovery without manual action | Pass, recovery 5 to 10 s |
| 5 Boot | No packet to the page's address while both containers reboot, services active after | Pass, 0 of 8 973 frames |
| 6 IPv6 | No IPv6 address visible, client IPv6 fails fast | Pass |
| 7 DNS filtering | All 126 host checks of the turtlecute test blocked, against a baseline with the filter off | 126 of 126, baseline 7 |
| 8 Essential services | No essential hostname blocked | 0 of 145 |
| 9 Filter bypass | DoH by name, DoH to listed IPs, DoT and forced plain DNS fail or are redirected | Pass, DoH by IP to an unlisted resolver works |
| 10 Retention | 0 canary matches in files, journal and raw volume, also after reboot | 0 |
| 11 Latency and sharing | Latency under load close to idle, no client starved | 47 ms under load (idle 38 ms), 1 074 + 402 Mbit/s with two clients |
| 14 Bypass mark | A marked socket reaches only the transport ports | TCP 443 connects, the rest blocked |
| 15 MTU | Large downloads finish, MSS 1240 on `eth1` | Pass |
| 16 Established flows | 0 packets outside the tunnel across route changes | 0 |
| 17 Exit failover | Traffic resumes on another node, 0 packets outside the tunnel, return to Lisbon | Madrid after 56 s, 0 packets |
| 18 Leak sweep | 15 of 15 probes as expected with the tunnel up and down, 0 leaked frames | 0 of 9 446 |
| 19 QUIC per service | Measurement, no threshold | Google 0, TikTok's CDN 335 too big |
| 20 Comparison | Measurement, no threshold | 1 371 against 718 Mbit/s |

Our original criterion for test 11 was a Jain index of at least 0.9. With two clients the raw index
is 0.829, because the phone reaches its Wi-Fi ceiling at 402 Mbit/s while the laptop takes 1 074
Mbit/s. We judge by max-min fairness: the client with the smaller demand got all of it. CAKE never
had to act. Test 7 passes at 126 of 126 domain checks. The four checks that run in the browser need
a content blocker, so a DNS filter reaches 97 % on that page.

## Discarded and incomplete runs

We discard a run only when the measurement itself was wrong, and we say so in
[`results/README.md`](../results/README.md).

- **Test 18, first run.** The classifier's regular expression matched no frame, so every frame
  counted as unparsed. The probes were identical and all passed. The reported run is the second.
- **Test 19, first run.** It counted packet length in prerouting. UDP GRO forwarding on `eth1`
  merges datagrams before that hook, so 835 packets looked too big while `IpFragFails` rose by 2. The
  script now counts the ICMP "fragmentation needed" errors that `vpn-a` sends.
- **Test 20, first run.** Its DNS metric timed random names of a public wildcard DNS service, which
  measured that service's authoritative server (110 ms in every setup), and it read the Windows
  cache. The metric now clears the cache and asks for popular names.
- **Test 11, laptop alone.** The laptop's download had a 35 s limit and stopped after 6 s of its
  phase. The limit is 60 s now. The single-client rate comes from test 20.

Test 5 also found a real bug in its first run (`gw-routing` ran before `eth1` had its address). We
kept that run as evidence and fixed `gw-routing`.

## Pending

Test 12 (isolation from a client outside the LAN) is pending. The procedure: the phone on mobile
data, `vpn-a` as exit node, "Allow LAN access" off, a capture on `vpn-a` for the phone's address.
Then open the home router, the Proxmox web interface, the AdGuard Home interface on `vpn-b`
through its LAN, transit and tailnet addresses, one by one, with a screenshot each. It passes when
the exit is Mullvad, none of the five addresses answers, the capture shows the phone's packets
dropped at `vpn-a` and DNS goes only through the gateway. The phone run of test 3 (leak pages and WebRTC) belongs to the
same session. Until then the threat model marks these controls as not yet verified.
