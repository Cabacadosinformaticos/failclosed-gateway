# Screenshots

Screenshots of the reference gateway: the Proxmox web interface and real terminal output from the
Proxmox host and both containers. Host and user names are hidden.

## Proxmox web interface

### Network of vpn-a

Network of vpn-a: eth0 on vmbr0 (192.168.1.24/24, gateway 192.168.1.1) and eth1 on the transit bridge vmbr9 (10.99.0.1/30).

![Network of vpn-a](pve-ct310-network.png)

### The Notes of CT 310 as rendered by Proxmox

The Notes of CT 310 as rendered by Proxmox: role, addresses, services, commands, files and install steps.

![The Notes of CT 310 as rendered by Proxmox](pve-ct310-notes.png)

### Options of vpn-a

Options of vpn-a: start at boot is on, with start order 3.

![Options of vpn-a](pve-ct310-options.png)

### Resources of vpn-a

Resources of vpn-a: 1 GiB memory, no swap, 2 cores, an 8 GiB root disk on local-lvm and the /dev/net/tun device for Tailscale.

![Resources of vpn-a](pve-ct310-resources.png)

### vpn-a (CT 310) is running in the Proxmox summary, with 2 CPUs, 1 GiB of memory and the Notes panel

vpn-a (CT 310) is running in the Proxmox summary, with 2 CPUs, 1 GiB of memory and the Notes panel. Shows status, CPU, memory, IPs (192.168.1.24 and 10.99.0.1) and the vpn-gateway tag.

![vpn-a (CT 310) is running in the Proxmox summary, with 2 CPUs, 1 GiB of memory and the Notes panel](pve-ct310-summary.png)

### Network of vpn-b

Network of vpn-b: eth0 on vmbr0 (192.168.1.25/24, gateway 192.168.1.1) and eth1 on the transit bridge vmbr9 (10.99.0.2/30).

![Network of vpn-b](pve-ct311-network.png)

### The Notes of CT 311 as rendered by Proxmox

The Notes of CT 311 as rendered by Proxmox: role, addresses, services, commands, files and install steps.

![The Notes of CT 311 as rendered by Proxmox](pve-ct311-notes.png)

### Options of vpn-b

Options of vpn-b: start at boot is on, with start order 2, so it starts before vpn-a (order 3).

![Options of vpn-b](pve-ct311-options.png)

### Resources of vpn-b

Resources of vpn-b: 1 GiB memory, no swap, 2 cores, an 8 GiB root disk on local-lvm and the /dev/net/tun device for Tailscale.

![Resources of vpn-b](pve-ct311-resources.png)

### vpn-b (CT 311) is running in the Proxmox summary, with 2 CPUs, 1 GiB of memory and the Notes panel

vpn-b (CT 311) is running in the Proxmox summary, with 2 CPUs, 1 GiB of memory and the Notes panel. Shows status, CPU, memory, IPs (192.168.1.25 and 10.99.0.2) and the vpn-gateway tag.

![vpn-b (CT 311) is running in the Proxmox summary, with 2 CPUs, 1 GiB of memory and the Notes panel](pve-ct311-summary.png)

### The Proxmox host network

The Proxmox host network: the transit bridge vmbr9 (no ports, no address) next to the LAN bridge vmbr0 (192.168.1.176/24 on nic1).

![The Proxmox host network](pve-host-network.png)

### The two gateway containers, CT 310 vpn-a and CT 311 vpn-b, both carry the vpn-gateway tag

The two gateway containers, CT 310 vpn-a and CT 311 vpn-b, both carry the vpn-gateway tag.

![The two gateway containers, CT 310 vpn-a and CT 311 vpn-b, both carry the vpn-gateway tag](pve-tree-tags.png)

## Installer

### Start of the installer dry run

Start of the installer dry run: the plan, then the first commands it would run (nothing is changed). Spare ids, addresses and bridge are used because the real ones exist.

![Start of the installer dry run](term-install-dry-run-plan.png)

## Installer menus

### Installer menu 3

Installer menu 3: choosing the AdGuard Home block list profile (normal is the default).

![Installer menu 3](term-menu-block-list-profile.png)

### Installer menu 2

Installer menu 2: the DoH block list for vpn-a.

![Installer menu 2](term-menu-doh-list.png)

### Installer screen

Installer screen: block list profiles with what each contains and its risk (top of the scrollable text).

![Installer screen](term-menu-profiles-text.png)

### Same screen scrolled down to the heavy and extreme profiles

Same screen scrolled down to the heavy and extreme profiles.

![Same screen scrolled down to the heavy and extreme profiles](term-menu-profiles-text-scrolled.png)

### Installer menu 1

Installer menu 1: the VPN exit provider for vpn-b (live whiptail screen in a dry run).

![Installer menu 1](term-menu-provider.png)

### Installer menu 4

Installer menu 4: the upstream DNS servers for AdGuard Home (quad9 is the default).

![Installer menu 4](term-menu-upstream.png)

## Host and containers

### Read-only health check of the live gateway

Read-only health check of the live gateway: 18 checks passed, 0 warnings, 0 failed.

![Read-only health check of the live gateway](term-gw-check.png)

### The block list profiles with their risk and memory need, and the start of the upstream list (rest trimmed)

The block list profiles with their risk and memory need, and the start of the upstream list (rest trimmed).

![The block list profiles with their risk and memory need, and the start of the upstream list (rest trimmed)](term-gw-dns-profile-list.png)

### What AdGuard Home on vpn-b is configured with now

What AdGuard Home on vpn-b is configured with now: profile, upstream, lists and servers.

![What AdGuard Home on vpn-b is configured with now](term-gw-dns-profile-show.png)

### Policy routing in vpn-a

Policy routing in vpn-a: table 100 sends everything to vpn-b (10.99.0.2), with a blackhole default behind it.

![Policy routing in vpn-a](term-ip-rule-route-table-100.png)

### Journald keeps its logs in memory only

Journald keeps its logs in memory only: Storage=volatile, files under /run, nothing written to disk.

![Journald keeps its logs in memory only](term-journald-volatile.png)

### The DoH resolver address set that vpn-a rejects on port 443 (first lines)

The DoH resolver address set that vpn-a rejects on port 443 (first lines).

![The DoH resolver address set that vpn-a rejects on port 443 (first lines)](term-nft-doh-set.png)

### vpn-a forward chain

vpn-a forward chain: policy drop, DoT (853) rejected, DoH addresses on 443 rejected, QUIC rejected, only tailscale0 to the transit link accepted.

![vpn-a forward chain](term-nft-forward-chain.png)

### Configuration of vpn-b

Configuration of vpn-b: unprivileged, TUN device, two interfaces (LAN and the transit bridge), 1 GB RAM. The description line is trimmed.

![Configuration of vpn-b](term-pct-config-311.png)

### The two gateway containers, vpn-a (CT 310) and vpn-b (CT 311), both running on the Proxmox host

The two gateway containers, vpn-a (CT 310) and vpn-b (CT 311), both running on the Proxmox host.

![The two gateway containers, vpn-a (CT 310) and vpn-b (CT 311), both running on the Proxmox host](term-pct-list.png)

### vpn-b services (AdGuard Home, exit watcher, Tailscale, nftables) active, and its timers, without any times

vpn-b services (AdGuard Home, exit watcher, Tailscale, nftables) active, and its timers, without any times.

![vpn-b services (AdGuard Home, exit watcher, Tailscale, nftables) active, and its timers, without any times](term-services-vpn-b.png)

### vpn-b has a Mullvad Lisbon node as its exit node (the line marked exit node)

vpn-b has a Mullvad Lisbon node as its exit node (the line marked exit node). Other devices trimmed.

![vpn-b has a Mullvad Lisbon node as its exit node (the line marked exit node)](term-tailscale-status-vpn-b.png)

### CAKE queue discipline on vpn-a tailscale0, with its traffic counters and no drops

CAKE queue discipline on vpn-a tailscale0, with its traffic counters and no drops.

![CAKE queue discipline on vpn-a tailscale0, with its traffic counters and no drops](term-tc-cake.png)

### vpn-a timers

vpn-a timers: the DoH and Tailscale address set refresh timers sit next to the system ones.

![vpn-a timers](term-timers-vpn-a.png)
