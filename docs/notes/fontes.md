# Fontes

CR, 2026-11-11 (atualizado a 2026-11-14)

Lista de leitura para o relatório inicial. Ordem: primeiro o que decide o desenho, depois o resto. Os links da Tailscale têm dois formatos (`/kb/...` e `/docs/...`), guardei o que abriu.

## Tailscale

- Exit nodes, https://tailscale.com/kb/1103/exit-nodes : como se anuncia e aprova um exit node, mais a regra com `autogroup:internet`.
- DNS in Tailscale, https://tailscale.com/kb/1054/dns : "Use with exit node" e "Override DNS servers". Ler duas vezes, a ordem dos resolvers não é garantida.
- Mullvad exit nodes, https://tailscale.com/kb/1258/mullvad-exit-nodes : o add-on, as licenças por dispositivo.
- Tailscale em LXC, https://tailscale.com/kb/1130/lxc-unprivileged : o `/dev/net/tun` num contentor sem privilégios.
- Termos, https://tailscale.com/terms : uso pessoal ou interno, sem revenda.
- Análise do TunnelVision, https://tailscale.com/blog/tunnelvision-analysis : que clientes ficam expostos.
- Código-fonte, https://github.com/tailscale/tailscale : `ipn/ipnlocal/local.go` (`checkExitNodePrefsLocked`) e `wgengine/router/osrouter/router_linux.go` (regras `ip rule`).

## Mullvad

- Blog sobre o fim do DNS público, https://mullvad.net/en/blog/2026/9/3/shutting-down-our-public-encrypted-dns-servers-and-sponsoring-quad9-instead : razão para não usar o DoH da Mullvad.
- Termos, https://mullvad.net/en/help/terms-service : proíbem prestar um serviço semelhante.
- Centro de ajuda, https://mullvad.net/en/help : limite de cinco dispositivos nas contas diretas.

## DNS e listas

- AdGuard Home, https://github.com/AdguardTeam/AdGuardHome/wiki : configuração, registo de consultas, upstreams.
- HaGeZi, https://github.com/hagezi/dns-blocklists : as listas Pro, Pro++, TIF e a lista só de DoH.
- OISD, https://oisd.nl : lista Big.
- Filtro DNS da AdGuard, https://github.com/AdguardTeam/AdGuardSDNSFilter
- Quad9, https://docs.quad9.net/ : endereços, DoH, o que filtram.
- Teste do browser, https://adblock.turtlecute.org e https://github.com/Turtlecute33/adblocktest : a lista dos domínios testados.
- Tranco, https://tranco-list.eu/ (Le Pochat et al., NDSS 2019) : amostra de sites populares para falsos positivos.

## Firewall e encaminhamento

- Wiki do nftables, https://wiki.nftables.org/ : cadeias, sets, `meta mark`.
- WireGuard em namespace, https://www.wireguard.com/netns/ : alternativa ao kill switch por firewall.
- Donenfeld (2017), https://www.wireguard.com/papers/wireguard.pdf
- CAKE, https://arxiv.org/abs/1804.07617 (Høiland-Jørgensen et al., 2018) : partilha justa de débito.
- Proxmox, https://pve.proxmox.com/wiki/Linux_Container : opções dos contentores.

## Artigos e normas

- Perta et al. (2015), https://petsymposium.org/popets/2015/popets-2015-0006.php : IPv6 e DNS.
- Xue et al. (2023), https://www.usenix.org/conference/usenixsecurity23/presentation/xue : TunnelCrack.
- Dimova et al. (2021), https://arxiv.org/abs/2102.09301 : CNAME cloaking.
- RFC 8484, https://www.rfc-editor.org/rfc/rfc8484 : DoH.
- Shostack (2014), Threat modeling: designing for security, Wiley : STRIDE.
- RGPD, https://eur-lex.europa.eu/eli/reg/2016/679/oj : artigos 5.º e 25.º.
- CVE-2024-3661 (TunnelVision) : opção 121 do DHCP.

## TODO

- [ ] Ler o RFC 8484 até ao fim, só li a parte da filtragem.
- [ ] Perguntar ao Tiago qual a versão do Proxmox, para a sintaxe do `dev0`.
- [ ] Procurar se a Tailscale tem uma política de uso aceitável (não encontrei).
- [ ] Ver se há mais artigos sobre filtragem por DNS (Khan 2018 e Ikram 2016 vêm na pesquisa do Tiago).
