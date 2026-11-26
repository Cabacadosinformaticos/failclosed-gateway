# Rascunho do plano de testes

TC e CR, 2026-11-14

Ainda nada foi testado. Os testes só começam com o protótipo montado. Esta lista é o que queremos mostrar, com a ideia de aceitação. A numeração pode mudar. Marcado entre parênteses quem executa.

1. Endereço de saída (TC): um cliente com o A como exit node vê um IP e um país da Mullvad nos sites de verificação. O IP público do servidor nunca aparece.
2. Fuga de tráfego (TC): captura com `tcpdump` na interface física do host durante uma sessão. Só podem aparecer os outros nós da Tailscale, os relays DERP, o servidor de coordenação e a Mullvad. Como provar que "nunca aparece"? Pedidos contínuos para um endereço conhecido?
3. Fuga de DNS (CR): site de teste de fugas só mostra o Quad9. Resolver da Mullvad no resultado quer dizer que o AdGuard Home foi contornado.
4. Falha do túnel (TC): provocar cada falha em separado (`tailscaled` do B parado, Mullvad bloqueada, tabela 52 vazia, trânsito em baixo no A). O cliente perde a ligação e a captura não mostra nada a sair. A ligação volta sozinha quando se repõe?
5. Arranque (TC): reiniciar os contentores com um cliente a enviar pedidos. Nada sai antes de o B ter o exit node ativo. Como saber o instante exato? `tailscale status`?
6. IPv6 (TC): os pedidos IPv6 falham depressa e não saem. Quão depressa? Ver o que se aceita.
7. Filtragem (CR): o teste adblock.turtlecute.org com as 126 verificações de domínio bloqueadas, comparado com uma execução sem filtragem e confirmado com `dig`. As quatro do browser à parte.
8. Funcionamento (CR): lista de serviços de uso diário (correio, logins da Microsoft e da Google, banca, YouTube, plataformas da universidade, lojas de aplicações). Cada um tem de fazer a tarefa principal. Falta fechar a lista.
9. Contorno do filtro (CR): browser com DoH num resolver público, por nome e por IP. Cliente com DoT ou DoQ. Um resolver DoH fora das listas fica registado como limitação.
10. Retenção (CR): depois de consultas únicas, reiniciar o serviço e o contentor. Nenhum dos domínios no disco do B, nem nos registos. Pesquisa direta no volume? Pensar como.
11. Débito e partilha (TC): iperf3 com vários clientes ao mesmo tempo, ver se recebem partes semelhantes. Medir a latência com carga. Critério ainda vago: que índice de justiça aceitamos? Qual o débito mínimo para dizer que passou?
12. Isolamento (CR): um cliente não chega à rede local, ao Proxmox, ao router, à rede de trânsito, ao SSH nem à interface do AdGuard Home.
13. Regras de acesso (CR): dispositivo fora do grupo não usa o A como exit node. Clientes autorizados só chegam ao B na porta 53.
14. Marca de bypass (TC): um processo no B com a marca `0x80000` só consegue enviar pela rede local nas portas do transporte da Tailscale.
15. MTU (TC): ficheiro grande e páginas pesadas sem bloqueios. Captura com o MSS ajustado.

## Dúvidas

- Falta um teste do exit node Mullvad com tráfego de terceiros. Faz parte do 1, mas talvez mereça entrada própria, é o risco principal (`tailscale-mullvad-addon.md`).
- O 11 depende da decisão sobre o teto por cliente (HTB ou só CAKE). Decidir antes de fechar o texto.
- Ordem: primeiro 1, 4 e 7. Os outros dependem de ter o kill switch escrito.
- Cada teste deve ficar ligado a uma ameaça de `ameacas-rascunho.md`.

## TODO

- [ ] Fechar a lista do 8.
- [ ] Decidir o limiar do 11.
- [ ] Preparar nomes únicos para o 10.
