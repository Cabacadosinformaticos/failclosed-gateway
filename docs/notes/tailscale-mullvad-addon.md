# Add-on Mullvad da Tailscale

TC, 2026-11-12

## Como funciona (pelo que li)

- Os servidores da Mullvad aparecem na lista de exit nodes da tailnet. Escolhe-se um e o tráfego sai por lá.
- A Tailscale gere as contas Mullvad. O utilizador não cria conta na Mullvad.
- Cada dispositivo ativa-se um a um: a chave WireGuard desse dispositivo é registada na Mullvad.- O tráfego vai direto do dispositivo para o servidor Mullvad, não passa pela Tailscale.
- A Mullvad não recebe a identidade do utilizador. A Tailscale consegue saber que utilizador usa que servidor (registos do cliente), a não ser que o envio de registos esteja desligado. Ver como se desliga (variável de ambiente do `tailscaled`, confirmar o nome na documentação).
- Licenças de cinco dispositivos. A página de preços diz 5 USD por mês por cada cinco (consultada a 2026-11-12). Está marcado como beta.
- Desde a versão 1.48.3 do cliente, o DNS de quem usa um exit node Mullvad vai para os resolvers da Mullvad dentro do túnel. O fecho do DoH público não deve afetar isto.

## Perguntas em aberto

- Um contentor que é exit node para outros e ao mesmo tempo usa um exit node Mullvad: a Tailscale não documenta. No código (`checkExitNodePrefsLocked`) o mesmo nó não pode anunciar e usar. Daí os dois contentores.
- No contentor B, o tráfego que chega do A sem a marca `0x80000` deve seguir a regra 5270 para a tabela 52. Se a tabela 52 estiver vazia, cai na principal e sai pela rede local. Isto é leitura do código, nunca vi a correr. Tem de ser testado, é a primeira coisa a fazer quando houver servidor.
- Um dispositivo Mullvad a transportar o tráfego de vários clientes conta como um dispositivo? Os termos da Tailscale falam em uso pessoal ou interno e os da Mullvad proíbem prestar um serviço semelhante. Não encontrei nada sobre este caso. Registar como risco.
- Plano B: conta Mullvad própria (cinco dispositivos nas contas diretas) com WireGuard à mão no B. Pior de gerir, mas não depende do add-on.
- Ver se vale a pena perguntar ao suporte da Tailscale. Falar com o César primeiro.

## LXC

- A Tailscale precisa de `/dev/net/tun` dentro do contentor.
- Contentor sem privilégios: a forma antiga é `lxc.cgroup2.devices.allow: c 10:200 rwm` mais um `lxc.mount.entry` para `/dev/net/tun`. No Proxmox mais recente parece haver a opção `dev0` no `pct`. Confirmar a versão e a sintaxe.
- Ver se o `net.ipv4.ip_forward` pode ser ligado dentro do contentor sem privilégios.
- O contentor partilha o kernel do host, por isso uma fuga do contentor é um risco que uma VM não teria. Apontar no modelo de ameaças.

## Ideias que já caíram

- Usar a aplicação da Mullvad em vez do add-on: não serve, queremos os exit nodes dentro da tailnet.
- Usar a DoH da Mullvad como upstream do DNS: ver `listas-dns.md`.

## TODO

- [ ] Ler a página 1258 até ao fim (limites de dispositivos).
- [ ] Ativar o add-on só no B, não no A.
- [ ] Passar as dúvidas dos termos ao César.
