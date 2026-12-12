# vpn-a (CT @CT_A@)

Tailscale **exit node** for the gateway. Clients pick it as their exit node, and it
forwards everything to vpn-b over a private transit link.

```
client -> vpn-a -> vpn-b -> @EXIT_NAME@
```

## Addresses

| What | Value |
| --- | --- |
| LAN (eth0) | `@IP_A@/24`, gateway `@GATEWAY@` |
| Transit (eth1) | `10.99.0.1/30` on `@TRANSIT_BRIDGE@` |
| Other container | vpn-b, CT @CT_B@, `@IP_B@` (transit `10.99.0.2`) |
| Exit | @EXIT_NAME@, chosen on vpn-b |
| DNS | vpn-b (`10.99.0.2`); clients use AdGuard Home on vpn-b |

## Services

| Unit | Job |
| --- | --- |
| `nftables` | Firewall; drops DoH to known resolvers (`@DOH_LIST@` list) |
| `gw-routing` | Policy route: client traffic goes to `10.99.0.2` |
| `gw-shaping` | CAKE per-client fairness on `tailscale0` |
| `tailscaled` | Tailscale; advertises the exit node |
| `gw-ts-update.timer` | Hourly refresh of the Tailscale address set |
| `gw-doh-update.timer` | Daily DoH list refresh (only used by `hagezi`) |

Check: `pct exec @CT_A@ -- systemctl is-active nftables gw-routing gw-shaping tailscaled`
and `pct exec @CT_A@ -- systemctl list-timers 'gw-*'`

## Commands

| Where | Command |
| --- | --- |
| Host | `bash install/gw-check.sh` (read-only health check) |
| vpn-a | `tailscale status` |
| vpn-a | `nft list ruleset` |
| vpn-a | `ip rule` and `ip route show table 100` |
| vpn-a | `/usr/local/sbin/gw-sets update-doh` (refresh the DoH set now) |

## Files

- `/etc/nftables.conf` (admin hosts: @ADMIN_HOSTS@)
- `/etc/gw/doh.conf`, `/etc/gw/doh-allow.txt`
- `/etc/sysctl.d/60-gateway.conf`, `/var/lib/gw/`
- `/usr/local/sbin/gw-routing`, `gw-shaping`, `gw-sets`

## After install

1. Log in: `pct exec @CT_A@ -- tailscale up --advertise-exit-node`
2. Approve vpn-a as an exit node in the Tailscale admin console.
3. On each client, choose vpn-a as the exit node.

Repository: https://github.com/Cabacadosinformaticos/failclosed-gateway
