# Esboço da arquitetura

TC, 2026-11-13 (CR comentou a 2026-11-14)

## Uma VM ou dois contentores

Ponto de partida: o vpn-pt, o protótipo pessoal, é uma VM só. Tudo no mesmo sítio: exit node, Mullvad, AdGuard Home.

Problema: a Tailscale não deixa o mesmo nó anunciar um exit node e usar outro (`checkExitNodePrefsLocked`). Uma VM sozinha não faz o que queremos sem truques, por isso o desenho passa a ter dois nós.

Dois contentores LXC ganham porque:

- Duas zonas de confiança. A recebe os clientes, B só fala com a Mullvad e corre o DNS.
- Dois kill switches, um por contentor. Se um falhar, o outro ainda segura.
- Nada de encaminhamento não documentado dentro de um nó que é ao mesmo tempo exit node e cliente de exit node.
- Um contentor consome menos que uma VM. Contra: partilha o kernel do host. CR acha que o risco é aceitável se forem contentores sem privilégios.

VM por nó fica como alternativa se os contentores derem problemas com o `/dev/net/tun`.

## Ligação de trânsito

- Bridge interna do Proxmox sem porta física (nome provisório `vmbr99`).
- Sub-rede `10.99.0.0/30`: A `10.99.0.1`, B `10.99.0.2` (a confirmar).
- Cada contentor tem duas interfaces: rede local (só para o transporte da própria Tailscale) e trânsito.
- Falta decidir se a administração entra pela rede local ou por Tailscale. Perguntar ao César.

## Diagrama

```text
cliente --(WireGuard/Tailscale)--> [A: tailscale0]
                                      |  ip rule: iif tailscale0 -> tabela dedicada
                                      |  rota por omissão: via 10.99.0.2
                                      |  (reserva: blackhole)
                                      v
                           bridge de trânsito 10.99.0.0/30
                                      |
                                      v
                                 [B: eth1]
                                      |  nftables: só sai por tailscale0
                                      |  masquerade
                                      v
                                [B: tailscale0] --> exit node Mullvad --> Internet

DNS: cliente -> A (DNAT porta 53) -> B (AdGuard Home) -> Quad9 por tailscale0
Transporte da Tailscale de A e B: fwmark 0x80000, sai pela rede local
```

## Encaminhamento

- No A, `ip rule` própria para o tráfego que entra por `tailscale0`, avaliada antes da principal. A tabela leva uma rota `blackhole` de reserva: se o trânsito cair, os pacotes são descartados em vez de irem para a tabela principal.
- DNAT no A: tudo o que vier dos clientes para a porta 53 vai para o B, mesmo que o cliente tenha escolhido outro resolver.
- Regras da Tailscale no Linux (lidas no código): prioridades 5210, 5230 e 5250 para a marca `0x80000`, 5270 para a tabela 52.
- MTU da `tailscale0`: 1280. Dois túneis seguidos, por isso ajustar o MSS. Ver o valor exato.

## Ideias ainda em cima da mesa

- Teto de débito por cliente com classes HTB, uma por cliente. Muito trabalho a manter. Ver se o CAKE sozinho chega para a partilha justa.
- Valores de partida dos recursos: A com 2 vCPU e 2 GiB, B com 4 vCPU e 4 GiB. Só a medir se se confirmam.

## TODO

- [ ] Desenhar o diagrama a sério no D2.
- [ ] Decidir os nomes das interfaces.
- [ ] Perguntar ao César se o AdGuard Home ouve só no endereço de trânsito e no Tailscale do B.
