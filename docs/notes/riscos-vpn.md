# Riscos conhecidos das VPN

TC, 2026-11-12

O que a literatura diz que falha nas VPN comerciais e o que isso muda no desenho.

## Perta et al. (2015), IPv6 e DNS

- Analisaram 14 clientes de VPN comerciais. A maioria deixava sair tráfego IPv6, porque só alterava as rotas IPv4. Confirmar o número exato no paper.
- Também mostram o desvio de DNS: o resolver continua alcançável fora do túnel.
- Para o desenho: as regras do nftables têm de cobrir IPv6 desde o início. Ideia: rejeitar o IPv6 dos clientes com ICMPv6 de destino inalcançável, para os clientes passarem logo a IPv4 sem esperar por tempo limite. Só abrir IPv6 se a Mullvad o suportar de ponta a ponta, ver.
- O DNS do próprio gateway também tem de sair pelo túnel, não só o dos clientes.

## Xue et al. (2023), TunnelCrack

- Abusam das exceções na tabela de encaminhamento do cliente. Dois ataques: LocalNet (tráfego para a rede local fica fora do túnel) e ServerIP (a exceção para o servidor VPN).
- Os números de clientes vulneráveis estão no resumo do artigo, copiar para o relatório depois de verificar.
- Para o desenho: o problema está no dispositivo, antes de o tráfego chegar ao gateway. O gateway não resolve. Ver o que a Tailscale diz sobre o acesso à rede local com exit node ativo.

## TunnelVision (CVE-2024-3661)

- Um servidor DHCP malicioso na rede do cliente usa a opção 121 para pôr rotas que desviam o tráfego do túnel.
- A análise da Tailscale diz que o Linux não é afetado. Ler outra vez a parte do macOS e do iOS.
- Risco residual, a declarar no relatório. Dizer aos utilizadores para não confiarem em Wi-Fi alheio sem mais nada?

## Dimova et al. (2021), CNAME cloaking

- Um rastreador disfarçado de subdomínio do site, com um CNAME para o domínio do rastreador.
- O AdGuard Home compara o destino do CNAME com as listas. Ver na documentação se isto vem ligado por omissão.
- Não resolve o caso de rastreadores servidos diretamente por endereços do próprio site. Fica como limite.

## RFC 8484, DoH

- O DoH esconde as consultas do filtro local. O RFC reconhece que a filtragem baseada em DNS em claro deixa de funcionar.
- Firefox: domínio canário `use-application-dns.net`. Se não resolver, desliga o DoH automático. Não vale para quem ligou o DoH à mão.
- Para o desenho: bloquear o canário, usar a lista só de DoH, redirecionar a porta 53 para o B e bloquear a 853 (DoT e DoQ). Falta tratar o DoH por IP na porta 443: um set no nftables do A? Ver.

## Resumo

| Risco | Onde se trata |
|---|---|
| IPv6 | Gateway |
| DNS fora do túnel | Gateway |
| Falha do túnel e arranque | Gateway |
| Rotas do cliente (TunnelCrack, TunnelVision) | Cliente, risco residual |
| CNAME cloaking | Lista de bloqueio, limite conhecido |
| DoH nos browsers | Gateway, parcial |

## TODO

- [ ] Ler o resto do artigo da TunnelCrack, só li o resumo.
- [ ] Ver se as falhas durante o restabelecimento do túnel (reconexão) merecem uma classe própria.
- [ ] Ideia que ainda está de pé: kill switch com namespace de rede em vez de firewall. Os dois contentores precisam da interface física, por isso fica só como alternativa.
