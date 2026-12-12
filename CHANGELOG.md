# Changelog

All notable changes to this project. Dates are in ISO format.

## [1.0.0] - 2026-12-12

### Added
- One-command installer for Proxmox VE (`install/install.sh`) with a dry-run mode.
- Continuous integration: shellcheck, Python syntax, nftables syntax, and a kill-switch test that
  loads both real firewalls into network namespaces and sends real packets.
- Documentation: architecture, threat model, design decisions, testing methodology and VPN
  provider options.
- Test 21 (`tests/test21-service-failures.sh`, `tests/test21-client.ps1`): AdGuard Home stopped on
  `vpn-b` for 40 s, then `vpn-a` crashed with `pct stop`, while a client checks its exit address
  and resolves fresh names every second. A positive control sends one test name to the house
  resolver with `nslookup`. Run 2 passes: DNS failed about 40 s, no Internet about 27 s, the home
  address never appeared and 0 of 196 581 frames leaked. Run 1 is not counted (its control never
  reached the house resolver) but caught one clear query from the browser. The residual risk is in
  the threat model.
- Test 15 script (`tests/test15-mtu-throughput.sh`: MSS capture and three timed downloads with
  cgroup samples of both containers) and a read-only script that collects the gateway facts the
  documentation quotes (`tests/collect-gateway-facts.sh`).
- Test 18 positive control: three frames deliberately allowed out of `vpn-a` must be classified as
  leaks. The classifier also recognises Tailscale's control and log servers by their ARIN blocks
  (192.200.0.0/24 and 199.165.136.0/24) and by TLS server name.
- CI negative control: after the cases run, the gateway tables are removed and the blocked cases
  must get through.
- One-line install (`install/bootstrap.sh`), like the Proxmox community scripts.
- Installer VPN provider menu: `--provider tailscale-mullvad` (default), `mullvad`, `proton`
  or `wireguard`, with guided steps to obtain a WireGuard configuration file and `--wg-config`
  for unattended runs. WireGuard providers are experimental.
- WireGuard exit variant for vpn-b under `gateway/variants/wireguard/`: a fail-closed ruleset
  with `wg0` for exit traffic and a systemd drop-in that starts `wg-quick@wg0` after nftables.
  The installer validates and normalises the provider file into `/etc/wireguard/wg0.conf`
  (mode 600), drops DNS and IPv6 entries, and loads the `wireguard` module on the host.
- `install/install.sh --check-wg-config PATH`: validate a WireGuard file and print the
  normalised configuration with the PrivateKey hidden.
- CI: nftables syntax check for the variant ruleset and a network-namespace kill-switch test
  for the WireGuard backend.
- Installer fixtures for the WireGuard validator under `tests/fixtures/wg/`.
- `gw-sets` (`gateway/common/usr/local/sbin/gw-sets`) and two nftables address sets. `ts_v4` (both
  containers) holds Tailscale's control and log blocks and the DERP relays from `tailscale debug
  derp-map` (93 relays on 11 December), refreshed hourly by `gw-ts-update.timer`, cached in
  `/var/lib/gw` and restored by a drop-in of `nftables.service` on every load. `doh_v4` (`vpn-a`)
  holds a curated list of 56 resolver addresses. Optional `hagezi` mode adds HaGeZi's DoH IP list
  (1 480 IPv4 addresses on 11 December), refreshed daily by `gw-doh-update.timer`, validated (500 to
  20 000 entries, no private ranges), applied in one nft transaction, the previous list kept on
  failure, with an allow file for false positives (`/etc/gw/doh.conf`, `/etc/gw/doh-allow.txt`).
- Installer option `--doh-list static|hagezi` (default `static`) with a menu.
- `install/gw-check.sh`: read-only host check of the containers, the drop policies, the units, the
  set sizes, the Tailscale login, the vpn-b exit address and the AdGuard Home filtering. The
  installer runs it with `--pre-login` at the end. 17 passed, 0 failed on the reference host.
- The project's own AdGuard Home list, `userfilters/gw-extra.txt`, as the fifth filter: 17 block
  rules, five hosts that the AdGuard DNS filter allows overridden with `$important`.
  superadblocktest.com: 410 of 482 blocked before it, 425 after (score 81, then 85).
- CI: cases for the DoH set, `gw-sets update-doh` (valid, too few, garbage, allow file, static
  mode), marked packets inside and outside `ts_v4` and `gw-sets update-ts`, in both network
  namespace tests. Fixtures under `tests/fixtures/doh/`.
- Block list profiles and upstream choice: `gw-dns-profile` on `vpn-b` (`list`, `show`, `apply`)
  with five profiles (`none`, `minimal`, `normal`, `heavy`, `extreme`) and 20 upstreams reached by
  address over DoH, or Mullvad's resolver inside the tunnel. Installer options `--filters` (default
  `normal`) and `--upstream` (default `quad9`) with a screen that lists what each profile holds and
  its risks; `vpn-b` gets 1536 MB with `heavy` or `extreme`. `gw-check` prints the profile and checks
  that `dns.google` is blocked (18 passed). 100 of 100 combinations pass AdGuard Home's config check.
- `user_rules` exception for `click.pstmrk.it`, an e-mail click tracker that the heavy profiles'
  phishing list blocks.
- Test 7 rerun on the `heavy` profile (12 December): 126 of 126 turtlecute hosts blocked.
- Test 12 (isolation from a client on mobile data) and the phone run of test 3, on 12 December:
  both passed.
- Evidence for the reruns on 11 December: tests 5, 14 and 18 with the address sets (0 leaked of
  656 052 and 10 225 frames in tests 5 and 18), `gw-check` and superadblocktest.com.

### Changed
- Test scripts read the Proxmox host and SSH key from `PVE_HOST` and `PVE_KEY`.
- The leak criterion is one rule for tests 5, 17 and 18: every frame both containers put on the
  bridge is classified, and anything that is not tunnel traffic, Tailscale coordination or LAN
  housekeeping is a leak.
- Every CI case has a listener at its destination, so a connection only fails when the firewall
  blocks it.
- Installer: refuses a transit bridge with ports or an address, restores the interfaces file on
  failure, aborts on an AdGuard Home download that cannot be verified unless `--allow-unverified`
  is given, sets the admin hosts from the host's own address, and the first Tailscale login goes
  through `gw-first-login`, which keeps the drop policies.
- DoH by IP on `vpn-a`: the hand-typed set of 18 addresses became a curated list of 56, each also
  in HaGeZi's DoH IP list or in a provider-owned /24.
- The four block rules moved from `user_rules` to `gw-extra.txt`; `user_rules` keeps the
  exceptions.

### Security
- The nftables ruleset stays loaded until shutdown ends: a systemd drop-in empties the `ExecStop`
  that flushed it. Test 5 run 3 had seen one client SYN leave `vpn-b` by `eth0` in that window.
- `vpn-b` forwards `vpn-a`'s traffic into the tunnel only to destinations outside the tailnet
  (`ip daddr != 100.64.0.0/10`).
- `tailscaled` and `gw-routing` require `nftables.service`, so nothing forwards without the
  firewall.
- Marked Tailscale traffic: TCP 80 and 443 and UDP 3478 with mark 0x80000 now need a destination
  in `ts_v4`. Before, a process able to set the mark could reach any Internet address on those
  ports from the home address (test 14 on 2 December: marked TCP 443 and 80 to 1.1.1.1 connected).
  After, every marked case outside the set gets no connection and the positive control to a
  Tailscale control address and a DERP relay still connects. A stale set loses a relay or the
  control connection and never lets traffic through. UDP from source port 41641 stays open (peer
  endpoints are dynamic), so a process that binds that port still leaves the tunnel.
- The installer passes file content to a container on stdin and creates it under umask 077, so
  the WireGuard private key never appears on the host's process list or with a looser mode.

## [0.1.0] - 2026-11-30

### Added
- vpn-a: exit node firewall, policy routing to vpn-b, CAKE shaping.
- vpn-b: Mullvad-only egress firewall, AdGuard Home configuration, exit failover (`gw-exitwatch`).
- Retention controls: journald in RAM, log filters, weekly TRIM.
- Tests 1 to 11 and 14 to 17 with their results (15 November).
- Tests 18 (leak sweep), 19 (QUIC per service), 20 (gateway against the alternatives) and the
  two-client run of test 11 (30 November).
- Test 13 was dropped.
