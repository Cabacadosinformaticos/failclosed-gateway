# Security policy

This gateway carries other people's traffic, so a flaw in it is a privacy flaw for every client.

## Reporting a vulnerability

Please report it privately through GitHub's "Report a vulnerability" button on this repository
(Security tab), not in a public issue. Include the file or rule involved, how to reproduce it and
what leaks or breaks. We answer within a week.

## In scope

- Any path by which client traffic or DNS leaves the host outside the Mullvad tunnel.
- Any way for a client to reach the host's LAN, the transit link or the administration ports.
- Client data written to disk or kept in logs.
- Ways around the DNS filter other than the known limits below.

## Known limits (not vulnerabilities)

- DoH by IP to a resolver missing from the block list bypasses the filter, not the VPN.
- A process inside a container that can set Tailscale's firewall mark can still send UDP from
  source port 41641 outside the tunnel, because peer addresses are dynamic. Marked TCP 80 and 443
  and UDP 3478 reach only Tailscale's control, log and DERP servers. Setting the mark needs root
  inside the container.
- Clients need their own kill switch while they are not connected to the tailnet.

See [docs/threat-model.md](docs/threat-model.md) for the full analysis.
