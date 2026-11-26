# Rascunho do modelo de ameaças

CR, 2026-11-14

Método: STRIDE (Shostack, 2014) aplicado aos elementos do fluxo de dados e às fronteiras de confiança. Primeira passagem, falta ordenar por gravidade.

## Elementos

Cliente, rede Tailscale, contentor A, rede de trânsito, contentor B, servidor Mullvad, resolver a montante (Quad9). O host Proxmox fica fora do modelo (assumido não comprometido). Tiago concorda?

## Ativos

- Tráfego dos clientes, em especial o IP público do servidor.
- Consultas DNS dos clientes.
- Configuração dos contentores e chaves de nó da Tailscale.
- Interface web do AdGuard Home.
- Disponibilidade da saída para a Internet.

## Atacantes

1. Operador de rede e ISP do servidor: vê a ligação física, não deve ver destinos nem DNS.
2. Sites e rastreadores: querem identificar e seguir os utilizadores.
3. Dispositivo da tailnet comprometido: tenta chegar à rede local ou à administração através do gateway.
4. Atacante numa rede Wi-Fi hostil onde está um cliente: rotas DHCP (TunnelVision).

Ficou de fora, por agora: a Tailscale e a Mullvad como atacantes. São terceiros de confiança, mas ver o que cada um pode observar.

## Ameaças, primeira lista

| STRIDE | Ameaça | Nota |
|---|---|---|
| Falsificação | Dispositivo fora da equipa usa o A como exit node | ACL com `autogroup:internet` |
| Falsificação | Conta de administração da Tailscale comprometida | A aprofundar no relatório (Tailnet Lock?) |
| Adulteração | Rotas do cliente alteradas (TunnelVision, TunnelCrack) | Risco no dispositivo, residual |
| Adulteração | Lista de bloqueio adulterada | Fontes fixas, HTTPS. A aprofundar no relatório |
| Adulteração | Processo no B põe a marca `0x80000` | Limitar as portas na interface da rede local |
| Repúdio | Sem registo de navegação | Escolha nossa, tem consequências para auditoria |
| Divulgação | Fuga de tráfego com o túnel em baixo | Kill switch nos dois contentores |
| Divulgação | Fuga de DNS e de IPv6 | DNS forçado para o B, IPv6 rejeitado |
| Divulgação | Histórico DNS em disco | Registo de consultas desligado, journald volátil |
| Negação de serviço | Um cliente ocupa a ligação toda | Partilha justa do débito. A aprofundar no relatório |
| Negação de serviço | Esgotar o conntrack | Medir o uso |
| Negação de serviço | A Mullvad suspende o acesso por abuso | Corta a saída de todos |
| Elevação de privilégio | Cliente chega à rede local ou ao Proxmox | Regras no A e no B |
| Elevação de privilégio | Fuga do contentor para o host | Risco do LXC, contentores sem privilégios |

## Perguntas

- A queda do B corta tudo. É efeito pretendido (falha fechada). Dizê-lo logo no início do capítulo.
- O A vê o tráfego depois de sair do WireGuard e a rede de trânsito não é cifrada. Pressuposto: A e host não comprometidos.
- Árvore de ataque para "tráfego fora da Mullvad"? Ramos prováveis: IPv6, DNS, falha ou arranque, rotas do cliente. Ver se compensa ou se a tabela chega.
- Que ameaça fica sem teste? Cruzar com `plano-testes-rascunho.md`.

## TODO

- [ ] Desenhar o diagrama do fluxo de dados com as fronteiras.
- [ ] Ordenar as ameaças por impacto.
- [ ] Acrescentar a retenção (RGPD, artigos 5.º e 25.º) à introdução.
