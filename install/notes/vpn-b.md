# vpn-b (CT @CT_B@)

Second hop of the gateway. Resolves DNS with **AdGuard Home** and sends all traffic out
through the VPN exit. The firewall is a kill switch: nothing leaves outside the tunnel.

```
client -> vpn-a -> vpn-b -> @EXIT_NAME@
```

## Addresses

| What | Value |
| --- | --- |
| LAN (eth0) | `@IP_B@/24`, gateway `@GATEWAY@` |
| Transit (eth1) | `10.99.0.2/30` on `@TRANSIT_BRIDGE@` |
| Other container | vpn-a, CT @CT_A@, `@IP_A@` (transit `10.99.0.1`) |
| Exit | @EXIT_NAME@ |
| DNS path | client -> Tailnet DNS (vpn-b) -> AdGuard Home -> `@UPSTREAM@` through the exit |

## DNS profile

Block lists `@FILTER_PROFILE@`, upstream `@UPSTREAM@`, memory @MEMORY@ MB.

## Services

| Unit | Job |
| --- | --- |
| `nftables` | Kill switch firewall |
| `AdGuardHome` | DNS filtering on port 53 |
[ts] | `tailscaled` | Tailscale; uses a Mullvad exit node |
[ts] | `gw-exitwatch` | Moves to a working exit node |
[wg] | `wg-quick@wg0` | WireGuard tunnel to the provider |
[wg] | `tailscaled` | Tailscale (no exit node) |
| `gw-ts-update.timer` | Hourly refresh of the Tailscale address set |

Check: `pct exec @CT_B@ -- systemctl is-active nftables AdGuardHome tailscaled @WATCH_UNIT@`

## Commands

| Where | Command |
| --- | --- |
| Host | `bash install/gw-check.sh` |
| vpn-b | `gw-dns-profile show`, `list`, `apply` |
| vpn-b | `tailscale status`, `nft list ruleset` |
[ts] | vpn-b | `touch /run/gw-exitwatch.pause` pauses gw-exitwatch, `rm` resumes |
[wg] | vpn-b | `wg show wg0 latest-handshakes` |

AdGuard Home UI: `http://@IP_B@:3000`, user `admin`, only from admin hosts
(@ADMIN_HOSTS@). Password file in vpn-b: `/root/adguard-admin.txt` (read it with
`pct exec @CT_B@ -- cat`, do not paste it anywhere).

## Files

- `/etc/nftables.conf`, `/etc/gw/dns.conf`
- `/opt/AdGuardHome/AdGuardHome.yaml`, `/opt/AdGuardHome/userfilters/gw-extra.txt`
- `/usr/local/sbin/gw-dns-profile`, `gw-first-login`, `gw-exitwatch`

## After install

[ts] 1. `pct exec @CT_B@ -- /usr/local/sbin/gw-first-login`, then enable the Mullvad add-on
[ts]    in the Tailscale admin console and select an exit node.
[wg] 1. Check the tunnel, then `pct exec @CT_B@ -- /usr/local/sbin/gw-first-login`.
2. Log in vpn-a and approve it as an exit node.
3. In Tailnet DNS, add vpn-b's Tailscale address (`tailscale ip -4`) with "Use with exit node".

Repository: https://github.com/Cabacadosinformaticos/failclosed-gateway
