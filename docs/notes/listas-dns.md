# Listas de bloqueio e upstream DNS

CR, 2026-11-13

Ainda só leitura. Nenhuma lista foi comparada com domínios reais, isso fica para quando houver o AdGuard Home a correr.

## Listas a avaliar

| Lista | O que é | Dúvida |
|---|---|---|
| HaGeZi Pro | Publicidade, rastreio e malware, nível equilibrado | Ponto de partida provável |
| HaGeZi Pro++ | Mais agressiva que a Pro | Ver se parte lojas e pagamentos |
| OISD Big | Lista curada, já a uso em casa | Sobrepõe-se muito à HaGeZi? |
| Filtro DNS da AdGuard | Lista da própria AdGuard | Ver falsos positivos em serviços de afiliados |
| HaGeZi TIF | Fontes de ameaças (malware, phishing) | Versão medium ou completa? |
| HaGeZi só DoH | Nomes de resolvers DoH conhecidos | Serve para travar o DoH nos browsers |

Ideia: juntar duas ou três listas em vez de uma só, desde que a soma não parta serviços do dia a dia. Medir também os falsos positivos, não só o que fica bloqueado. Para isso, uma amostra da Tranco e uma lista de serviços essenciais feita à mão (logins, atualizações, banca portuguesa, serviços públicos, Tailscale, Mullvad).

## Lista completa de DoH, VPN, Tor e proxy

A HaGeZi tem uma versão que inclui serviços de VPN. Confirmei ao abrir a lista: contém `tailscale.com` e `mullvad.net`. Não pode ser usada, cortava os próprios clientes. Usar só a lista de DoH.

## Teste adblock.turtlecute.org

- 130 verificações.
- 126 são verificações de domínio: o browser tenta contactar um host (publicidade, análise, telemetria de fabricantes) e passa se o pedido falhar.
- 4 correm no próprio domínio do teste (dois scripts, dois elementos cosméticos). Um filtro DNS não as apanha, é preciso um bloqueador no browser (uBlock Origin).
- A página diz que só com DNS o máximo ronda os 97%.
- Objetivo proposto: 126 em 126 por DNS. As outras quatro são mostradas à parte.
- Atenção: um pedido que falha por tempo esgotado também conta como bloqueado. Fazer sempre uma execução com a filtragem desligada e confirmar cada host com `dig`.

## Upstream depois do fecho do DNS da Mullvad

- A Mullvad desligou o DoH e o DoT públicos a 2026-11-02 e passou a patrocinar o Quad9. Isto invalidou a ideia de usar o resolver da Mullvad como upstream do AdGuard Home.
- Decisão provisória: Quad9 por DoH.
- Escrever o IP do Quad9 na configuração em vez do nome, para o AdGuard Home não precisar de resolver nada antes de o túnel existir.
- O B só sai por `tailscale0`, por isso as consultas ao Quad9 saem pela Mullvad. O Quad9 vê o IP da Mullvad.
- Pergunta: o DoH acrescenta alguma coisa dentro de um túnel WireGuard? Acho que sim, o que fica entre a Mullvad e o Quad9 já não vê as consultas em claro. Confirmar com o Tiago.
- Ver se a variante com filtragem do Quad9 duplica o trabalho das nossas listas.

## TODO

- [ ] Descarregar as listas e contar entradas.
- [ ] Escolher a variante da TIF.
- [ ] Perguntar ao Tiago se o AdGuard Home pode ficar só no B.
- [ ] Testar se o domínio canário do Firefox (`use-application-dns.net`) está bloqueado.
