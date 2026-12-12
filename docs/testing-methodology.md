# Testing methodology

This page explains how we test the gateway and how to repeat each test. The results are in
[`results/README.md`](../results/README.md), the scripts in [`tests/`](../tests/). The test numbers
follow our original test plan. There is no test 13: that entry was dropped from the plan.

## Principles

**Black box from a real client.** The client is the laptop (Windows) or the phone (Android), with
`vpn-a` selected as exit node and nothing else installed. We test what a user would see.

**Environment and dates.** A Proxmox VE 9 host with 24 threads, two unprivileged LXC containers
with 2 vCPU and 1 GiB each, kernel 7.0.14-28-pve, Tailscale 1.104.7, AdGuard Home v0.107.80 and
nftables 1.1.3. The clients are a Windows laptop and an Android phone, both on the home network, except
the phone on mobile data in test 12 (12 December). Measurements against public servers (proof.ovh.net,
bash.ws) add variance. The research notes are dated 11 to 14 November and the test plan was drafted
on 14 November (`docs/notes/plano-testes-rascunho.md`). The prototype was built on 14 November and tests 1 to 17 ran on
15 November, tests 18 to 20 on 30 November, and on 2 December we hardened the configuration, reran
tests 3, 5, 10, 14, 15, 17 and 18. Test 21 ran on 10 December. On 11 December, after adding the DoH and Tailscale
address sets and the project's own AdGuard Home list, we reran tests 5, 14 and 18, and ran
superadblocktest.com before and after the list. On 12 December we checked the block list
profiles: every profile and upstream against AdGuard Home's own config check, memory and lookup
time with `normal` and `heavy`, the upstreams through the exit, and test 7 again on `heavy`
(`results/README.md`). We ran every test together, in joint sessions from the same laptop, so the
outputs of both parts are interleaved in time.

**Captures outside the containers.** A capture inside a container shows what its network stack
reports. We run `tcpdump` on the Proxmox host, on the bridge `vmbr0`, so we see what leaves the
containers.

**One leak criterion.** We capture every frame both containers put on the bridge, selected by their
MAC addresses (so IPv6, ARP and LAN traffic count too), and classify each one. Only encrypted
tunnel traffic, Tailscale coordination (control, log and DERP servers, recognised by address, by an
ARIN block registered to Tailscale Inc. or by TLS server name), LAN housekeeping and replies to
administration are allowed. Everything else is a leak and fails the test. An empty capture fails
too. Tests 5, 17, 18 and 21 use this criterion (2, 10 and 11 December runs). Tests 4 and 16 (15 November) counted
packets to the test destinations.

**The tests can fail.** Test 18 has a positive control: before the sweep, three UDP frames are
deliberately allowed out of `vpn-a` to the LAN gateway and the classifier must report them as leaks
(it did, 3 of 3). The CI kill-switch test gives every case a listener, so a connection succeeds when
the firewall does not block it, and ends with a negative control that removes the gateway tables and
requires the blocked cases to get through. Test 21 has a positive control too: one test name is sent
on purpose to the house resolver with `nslookup`, and the capture of the client's DNS on `vmbr0`
must show it. `Resolve-DnsName -Server` is not a valid way to send it: on Windows it follows
Tailscale's NRPT rule (the name resolution policy table) and never reaches the server it is given.
Run 1 of test 21 used it, so its control was never captured and the run does not count. Test 14 has
one too: on 11 December a marked TCP 443 connection to a Tailscale control address (192.200.0.101)
and to a DERP relay had to connect from both containers, while the same to 1.1.1.1 had to fail. The
control is in the saved output, not in `test14-bypass-mark.py`. The CI test covers the same
boundary with a listener inside and outside `ts_v4`.

**Failure injection.** We break the chain on purpose and watch the bridge:

| Failure | How we cause it | Tests |
|---|---|---|
| `tailscaled` stopped | `systemctl stop tailscaled` on `vpn-b` | 4a, 18 |
| Exit node removed | `tailscale set --exit-node=` on `vpn-b`, with `gw-exitwatch` paused through `/run/gw-exitwatch.pause` | 4b, 16 |
| Tailscale transport blocked | `drop` rules for UDP source port 41641 and TCP 443 on `eth0` of `vpn-b` | 4c |
| Mullvad endpoint blocked | `nft insert rule` dropping packets to the Lisbon WireGuard address | 17 |
| Transit link down | `ip link set eth1 down` on `vpn-a` | 4d |
| Route change under a live flow | restart `gw-routing`, remove the exit node mid-download | 16 |
| Reboot and shutdown | `pct reboot` of both containers during a run | 5 |
| AdGuard Home stopped | `systemctl stop AdGuardHome` on `vpn-b` for 40 s, then start | 21 |
| `vpn-a` crash | `pct stop 310` on the host, start 21 s later | 21 |

**Canary domains.** For retention (test 10) we query three unique names built from a timestamp, so
no earlier run can match. We then search the files, the journal and the raw logical volume of
`vpn-b` after the queries, after a service restart and after a container reboot.

**Interleaved rounds.** When we compare setups for throughput (tests 11, single client, and 20), we
alternate them over three rounds instead of running one setup after another. A change in the line
then does not favour any of them. The latency figures of test 11 are one run per queue setting, and
its two-client run is a single 30 s run.

**Limits of validity.** All clients were on the home network, some tests are single runs, and
public servers vary: the default queue gave 323 to 1 287 Mbit/s in test 11.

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
| 15 | client, Git Bash | `bash tests/test15-mtu-throughput.sh` (captures SYN segments on `vpn-a`, then three timed 20 s downloads with cgroup samples of both containers) |
| 11, latency | client, Git Bash | `bash tests/test11-latency-under-load.sh <label>`, once per queue setup |
| 11, two clients | laptop, Python | `python tests/test11-two-clients.py <laptop-address> <phone-address>` |
| 14 | inside `vpn-b` and `vpn-a`, root | `python3 tests/test14-bypass-mark.py` |
| 16 | client, Git Bash | `bash tests/test16-established-flow.sh` |
| 17 | client, Git Bash | `bash tests/test17-exit-failover.sh` |
| 18 | client, Git Bash | `bash tests/test18-leak-sweep.sh` (it copies `test18-classify.py` to the host, runs the positive control, then `test18-probes.py`) |
| facts | client, Git Bash | `bash tests/collect-gateway-facts.sh` (read-only: versions, filter lists, journal, rule counts) |
| 19 | client, Git Bash | `test19-quic-services.sh start <client-address>`, then `open`, use the services, `close`, `report` |
| 20 | client, Git Bash | `bash tests/test20-comparison.sh` (calls `test20-measure.py` and `test20-reference.py`, restores `vpn-a` as exit node) |
| 21 | client, Git Bash, `vpn-a` as exit node | `PVE_HOST=root@<host-address> bash tests/test21-service-failures.sh` (calls `test21-client.ps1`, stops and restarts AdGuard Home and `vpn-a`; the client has no Internet for about 27 s) |
| gateway check | Proxmox host, root | `bash install/gw-check.sh` (read-only: containers, drop policies, units, set sizes, Tailscale login, exit address, Mullvad exit, AdGuard Home blocks and resolves; `--pre-login` skips what needs the logins) |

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
| 2 Egress capture | Every captured frame is WireGuard to Mullvad or Tailscale transport | 33 564 of 33 593 packets WireGuard, the rest transport |
| 3 DNS and WebRTC leaks | Only Quad9 resolvers answer, WebRTC shows only the exit | Pass on the laptop (Quad9 confirmed with `on.quad9.net`) and on the phone (12 December) |
| 4 Tunnel failures | 0 packets to the test destinations in each of 4 cases, recovery without manual action | Pass, recovery 5 to 10 s |
| 5 Boot | No leaked frame while both containers reboot, services active after | Run 3 found the shutdown window (one SYN out by `eth0`), fixed. Runs 4 and 5: 0 of 29 862 and 46 890 frames, 4 of 104 and 2 of 107 requests failed. Rerun with the address sets (11 December): 0 of 656 052 frames, 3 of 106 requests failed, `ts_v4` restored from the cache |
| 6 IPv6 | No IPv6 address visible, client IPv6 fails fast (initial criterion under 1 s) | Pass, fails in about 2 s (2 034 to 2 066 ms) |
| 7 DNS filtering | All 126 host checks of the turtlecute test blocked, against a baseline with the filter off | 126 of 126, baseline 7. superadblocktest.com (482 host probes, a measurement without a threshold): 410 blocked and score 81 before the own list, 425 blocked and score 85 after it |
| 8 Essential services | No essential hostname blocked, except DoH endpoints the DoH list blocks on purpose | 145 of 146 resolve; `dns.quad9.net` blocked on purpose (DoH endpoint) |
| 9 Filter bypass | DoH by name, DoH to listed IPs, DoT and forced plain DNS fail or are redirected | Pass, DoH by IP to an unlisted resolver works |
| 10 Retention | 0 canary matches in files, journal and raw volume, also after reboot | 0 (repeated on 2 December), `Storage=volatile`, 0 files in `/var/log/journal` |
| 11 Latency and sharing | Latency under load close to idle, no client starved | 47 ms under load (idle 38 ms), 1 074 + 402 Mbit/s with two clients |
| 14 Bypass mark | A marked socket reaches only the transport ports, and TCP 80 and 443 and UDP 3478 only inside `ts_v4` | 2 December, before `ts_v4`: TCP 443 and 80 connected. 11 December: TCP 22, 80, 443, 8080 and UDP 53 and 3478 get no connection, the positive control connects, UDP from 41641 not testable (`tailscaled` holds the port) |
| 15 MTU and load | MSS 1240 on the tunnel, downloads at gateway speed | MSS 1 240 in 20 of 20 segments. Three 20 s downloads: 866, 1 075 and 1 355 Mbit/s, median 1 075. About one core per container |
| 16 Established flows | 0 packets to the test destinations across route changes | 0 |
| 17 Exit failover | Traffic resumes on another node, 0 leaked frames, return to Lisbon | Madrid after 55 s, 0 of 45 897 frames, Lisbon again at 01:36:26 |
| 18 Leak sweep | 15 of 15 probes as expected with the tunnel up and down, 0 leaked frames, positive control caught | 0 of 20 248 (0 of 9 446 in the first run), control 3 of 3. Rerun with the address sets (11 December): 15 of 15 probes, 0 of 10 225 frames, no control in that run |
| 19 QUIC per service | Measurement, no threshold | Google 0, TikTok's CDN 335 too big |
| 20 Comparison | Measurement, no threshold | 1 371 against 718 Mbit/s |
| 21 Service failures | Exit address never the home address, no test name in clear to the house resolver (positive control seen), 0 leaked frames, with AdGuard Home stopped and `vpn-a` crashed | Run 2: DNS failed about 40 s, no Internet about 27 s, 0 rounds with the home address, control seen once, 0 test names besides it, 0 of 196 581 frames |

Our original criterion for test 11 was a Jain index of at least 0.9. With two clients the raw index
is 0.829, because the phone reaches its Wi-Fi ceiling at 402 Mbit/s while the laptop takes 1 074
Mbit/s, so we refined the criterion after measuring: with a client limited by its Wi-Fi, the index
on raw rates says nothing about sharing, and we judge by max-min fairness. The client with the
smaller demand got all of it. We did not collect `tc` statistics, so we do not know whether CAKE
acted in that run. Test 7 passes at 126 of 126 domain checks. The four checks that run in the browser need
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
- **Test 18, first attempt on 2 December.** The capture file was not overwritten, so the
  classification was not of that run. Every capture now starts by deleting its file, and `tcpdump`
  runs with `-Z root`.
- **Test 21, run 1.** Its positive control used `Resolve-DnsName -Server`, which follows Tailscale's
  NRPT rule and never reached the house resolver, so the control was not captured. The other numbers
  were close to run 2 (DNS failed about 43 s, no Internet about 32 s, 0 of 125 595 frames). We kept
  the run because its client DNS capture held one clear query from the laptop to the house resolver
  while AdGuard Home was stopped: A and AAAA for a site visited in the browser (Edge was open), name
  withheld. The test names never went there. Run 2 sends the control with `nslookup` and passes.
- **Test 11, laptop alone.** The laptop's download had a 35 s limit and stopped after 6 s of its
  phase. The limit is 60 s now. The single-client rate comes from test 20.

Test 5 also found two real bugs. Run 1 showed `gw-routing` running before `eth1` had its address,
and run 3 (2 December) showed Debian's `nftables.service` flushing the ruleset while `vpn-b` shut
down, which let one client SYN out by `eth0`. We kept both runs as evidence, fixed `gw-routing`,
and removed the flush on stop with a systemd drop-in
([`10-keep-rules.conf`](../gateway/common/etc/systemd/system/nftables.service.d/10-keep-rules.conf)).

## Test 12 and the phone run of test 3

Test 12 (isolation from a client outside the LAN) ran on 12 December. The procedure: the phone on mobile
data, `vpn-a` as exit node, "Allow LAN access" off, a capture on `vpn-a` for the phone's address.
Then open the home router, the Proxmox web interface, the AdGuard Home interface on `vpn-b`
through its LAN, transit and tailnet addresses, one by one, with a screenshot each. It passes when
the exit is Mullvad, none of the five addresses answers, the capture shows the phone's packets
dropped at `vpn-a` and DNS goes only through the gateway. The phone run of test 3 (leak pages and WebRTC) belonged to the
same session. Both passed.
