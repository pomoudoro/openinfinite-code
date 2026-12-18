# Pool de túneis (WPOOL) — como funciona por dentro

> Para usar o pool não é preciso ler isto: veja o [README](../README.md). Aqui ficam os detalhes técnicos, os comandos do `warp-pool.ps1` e os testes.

O pool cria **N túneis WARP** com **um proxy local por slot**: cada instância sai pelo seu próprio proxy/IP. Ele é o provider por trás de `EGRESS=WIREGUARD`, não um novo modo de egress.

## Como funciona

- Cada slot tem identidade wgcf própria, um `wireproxy` e um proxy HTTP local na porta `WPOOL_PORT_BASE + número do slot` (slot 1 usa `base+1`).
- O IPv4 free do WARP é CGNAT compartilhado: todos os devices saem pelo mesmo IPv4. O pool usa o **IPv6 por device** para distinguir as saídas; por isso um slot só é aceito se o trace retornar IPv6 e `warp=on`.
- O perfil é normalizado com `::/0` no `AllowedIPs`, `DNS = 1.1.1.1` e peer literal `162.159.192.1:2408` (o hostname `engage.cloudflareclient.com` resolve AAAA primeiro e o handshake morre neste host).
- O perfil ganha `PersistentKeepalive = 25`: slot parado não perde o mapeamento UDP do roteador.
- O launcher é o provider de `EGRESS=WIREGUARD`: cada janela faz `claim` do menor slot livre, `rotate` só do seu slot e `release` ao fechar.
- **Uma janela = um servidor próprio (v2.63):** no modo CLI, a janela do pool abre o OpenCode com `--standalone`, um servidor privado nascido com o proxy do seu túnel, e nunca reinicia o serviço de fundo compartilhado. Antes, cada janela reiniciava esse serviço com o próprio proxy e a última a abrir levava todas (e o Desktop) para o seu IP.
- **Desktop é um só (v2.63):** o app Desktop abre uma vez por máquina e fica com o serviço compartilhado. Com `MULTI_INSTANCE=1`, se outra janela do launcher já abriu o Desktop, a nova janela avisa e abre o OpenCode no terminal (CLI), com túnel próprio.
- **Todos os túneis ocupados (v2.63):** a janela pede mais um túnel (`-Action grow`, até `WPOOL_MAX`, padrão 8) e espera até ~1 min por um livre. Se nada vagar, ela sai pelo **WARP**, nunca direto pelo IP de casa. A fila faz o mesmo: o pedido continua na fila em vez de virar `failed_other`. Só janelas com o método **WIREGUARD** usam o pool; uma janela em WARP, Tor ou lista de proxies continua no seu egress (o `launcher.log` avisa: `only a WireGuard window takes a pool slot`).
- **Dono do claim:** o claim registra o processo que ficou vivo (a janela `cmd.exe` do launcher ou o dispatcher), por PID + horário de início. Enquanto ele vive, o slot é dele; quando ele fecha, `reap` (ou o próximo `claim`) libera. `WPOOL_LEASE_MIN` só vale para claims antigos, sem dono registrado.
- `pool\pool-status.json` guarda `up`, `distinct`, `portBase` e a tabela de slots; `pool\claims\<instância>.json` guarda `instance/slot/port/proxy/ip/owner`; `instances\<instância>\egress.json` diz por onde aquela instância sai; `pool-config.json` fixa `portBase`/`count` para os comandos seguintes não trocarem de base. Cada arquivo mutável tem lock próprio (`<arquivo>.lock`) e é gravado de forma atômica (tmp único + troca), então status, verify, daemon, claim e rotate nunca leem JSON pela metade nem disputam um `.tmp` fixo. O cooldown de rotação automática fica em `slot.json` (`lastSelfRotateAt`) e vale entre processos.
- Cada `wireproxy` nasce destacado (sem herdar handles nem console, fora do job de quem chamou): fechar a janela que subiu o pool não derruba os slots, e quem chama o script por pipe não fica esperando.
- `up` tem trava própria (`pool\up.lock`) e cada ação pega o lock do slot (`pool\slotNN.lock`): dois `up`, o daemon e um `rotate` nunca sobem dois `wireproxy` na mesma porta. Porta ocupada por outro programa falha o slot em vez de medir o proxy alheio.
- O daemon checa saúde a cada `WPOOL_HEALTH_SEC`. Um trace perdido só marca `degraded`; a segunda falha seguida reconstrói o slot (processo morto, `warp=off` ou porta fechada reconstroem na hora). Falhas repetidas têm backoff e, a cada 4 ciclos, tentam identidade nova. Colisão de IP gira o slot mais novo. `down` grava `stop.flag` para o daemon não ressuscitar os túneis.
- **Medido:** o IPv6 de saída de um túnel vivo muda sozinho de tempos em tempos (mesmo processo, IP novo depois de um rehandshake). Os slots continuam com IPs distintos entre si; o daemon registra `ip-drift` e atualiza claim e `egress.json`.
- **App WARP:** em **modo proxy** (`warp-cli settings` → `Mode: WarpProxy`, como neste projeto) os túneis do pool saem pela rota normal e nunca passam pelo app: não há conflito. Só o **modo túnel** pode capturar o UDP do pool; com `WPOOL_ALLOW_WARP_TUNNEL=0` o `up` recusa (exit 6) enquanto o app estiver conectado em modo túnel. Medido: 5 MB a ~15 MB/s e upload de 2 MB em 0,6 s por um slot; `opencode.ai` vê o IPv6 do slot.
- **Checagem no host da API (v2.63):** o trace do pool e o pré-voo da fila usam `https://opencode.ai/cdn-cgi/trace`, o mesmo host da API: um slot aprovado prova que o OpenCode vê o IP daquele túnel.
- **Vigia destacado (v2.63):** o boot (`up` + `daemon`) nasce com `-Action spawn`, fora do console da janela. Fechar a janela que subiu o pool não derruba mais o vigia.
- **Limite por IP ou por faixa? (v2.63, respondido na 1.11):** cada rotação grava `pool\rotation-history.jsonl` com o `/64` do IP antigo e do novo e quanto tempo o antigo durou. `-Action stats` resume isso, `-Action diagnose` responde esta pergunta. Medido em 15/12 em 1682 trocas: saída nunca usada caiu no limite em menos de 60 s em 2 de 270 (0,7%); saída já usada, em 197 de 1409 (14%). **O limite segue o `/64`**, não o endereço, então desde a 1.11 `WPOOL_DEDUPE_PREFIX=64` é o padrão (um `0` antigo também vale 64; `128` compara o endereço completo): a troca recusa um IP que só muda o sufixo dentro de um `/64` que já serviu (conta em `same64`, evento `same64-refused`), e o `status` marca `degraded` quando dois slots caem na mesma `/64`. O `-Reason` da troca leva junto `-Cause/-Source/-Matched/-Streak`, gravados no histórico e mostrados no console.
- **Famílias queimadas (v2.63.1, histórico; a regra atual é a da 1.4 abaixo):** medido em 26/11: IPs `2a09:bac5:…` duraram 8 a 22 min de uso, enquanto **todo** IP `2a09:bac1:…:36a8` (a faixa que o app WARP também entrega, compartilhada por muita gente) bateu o limite de novo em 10 s, e a janela ficava num loop de trocas a cada 10 s. Agora o launcher informa o motivo da troca (`-Reason quota|watcher`) e o pool guarda, por família (os primeiros 32 bits do IPv6), quantos IPs bateram o limite em menos de 2 min e quantos duraram 5 min ou mais (`pool\families.json`). Família com 2+ quedas rápidas e nenhum sucesso nas últimas 2 h é **queimada**: a troca recusa esses IPs (até 4 reconexões trocando de endpoint, depois identidade nova), o `claim` entrega primeiro túneis de família boa e o `status` marca `(burned)`. Recusas aparecem como `exit-refused` em `recovery-events.jsonl`; `-Action stats` mostra a tabela de famílias.
- **Família = faixa estreita (warp-pool 1.4):** os primeiros 32 bits misturavam faixas boas e ruins. Medido em 26/11 (25 trocas): dentro de `2a09:bac5` o grupo `…:243c::39c:N` caía em 8 a 89 s, enquanto `…:297d::422:N`, `…:1c8c::2d8:N` e `…:1c96::2d9:N` duravam de 5 a 35 min. Agora a família é `h1:h2:*:h4::sufixo` (ex.: `2a09:bac5:*:243c::39c`; o 3º hextet só acompanha o endpoint). A memória fica em `pool\families-v2.json`, semeada na primeira execução a partir de `rotation-history.jsonl`. **Queimada** = 2+ quedas rápidas nas últimas `WPOOL_BURNED_TTL_HOURS` (72 h desde a 1.9; era 24 h) e as duas últimas foram rápidas; uma família que funcionou de manhã e passou a queimar é recusada logo, e um IP que dura a libera de novo.
- **Túnel livre em família queimada é trocado (1.4):** no `up` e a cada ciclo do vigia, um slot sem dono numa família queimada gira para uma família boa (evento `burned-replace`). Em 27/11, depois de religar o PC, os 4 túneis voltaram em famílias queimadas.
- **4 túneis = 4 famílias (1.4):** com `WPOOL_FAMILY_DEDUPE=1` (padrão), dois slots livres na mesma família contam como repetidos e o de cima gira (evento `family-collision`). Slot em uso nunca é girado por isso. Trocas automáticas têm pausa de 10 min por slot, para não registrar identidades em loop quando não há família livre.
- **Troca instantânea (1.5):** quando o limite volta (`-Reason quota|watcher`), a janela Desktop passa `-Swap -Instance` no `rotate`. Se houver um slot **livre**, `up`, numa família boa e diferente da que queimou, o claim muda para ele na hora (nova porta; o launcher reinicia o serviço com o proxy novo). O slot antigo fica livre com o IP em `burned[]`, vai para o fim da fila do `claim` e o vigia o gira em segundo plano. Sem reserva boa, cai na troca normal. Eventos: `swap` em `recovery-events.jsonl` e linha com `"swap": N` em `rotation-history.jsonl`. Janela no terminal não usa (o servidor `--standalone` nasceu com a porta antiga). Desligar: `WPOOL_FAST_SWAP=0`.
- **Arranque sem troca à toa (1.10):** medido em 02/12, toda janela que abria forçava uma troca de IP no slot que acabou de pegar, mesmo num slot limpo e de família boa: 5 a 60 s a mais por janela, e uma vez a troca esgotou as tentativas e deixou o slot 1 em `243c::39c` (queimada) quando ele estava em `3cd::61` (boa). Agora a primeira troca de uma janela vai com `-Reason boot`: slot **fresco** (responde, família não queimada, IP fora do próprio `burned[]`) fica como está (evento `boot-fresh`); slot ruim tenta primeiro a troca instantânea para uma reserva boa, também em janela de terminal (o servidor `--standalone` ainda não nasceu), e só então gira. Se a troca terminar numa família queimada, tenta a reserva de novo. A troca de boot não conta como limite na memória de famílias.
- **IP usado não passa para a próxima janela (1.10):** ao `release`, ao `reap` e quando um `claim` recolhe um slot de dono morto, o IP que a janela usou vai para o `burned[]` do slot. A janela seguinte não o recebe como fresco, o `claim` o deixa por último e o vigia o gira em segundo plano.
- **Slot que morreu na troca (launcher 2.64.1):** se a troca deixa o túnel sem resposta, a janela devolve o slot e pega outro (ou pede mais um com `grow`); na segunda falha sai pelo WARP, como com o pool cheio. Antes caía no caminho WireGuard antigo, que não tem `.conf`, e parava em "Continuar em direto?". Um `claim` que sai com erro (1 a 6) é tentado mais uma vez e o código fica no `launcher.log`.
- **Escala: 24 túneis, teto 32 (1.12):** o teto do pool era um `16` fixo no código e a UI parava em 16. Agora `WPOOL_MAX_HARD` (padrão **32**, máximo 64) limita `WPOOL_COUNT` e `WPOOL_MAX`, e o teto de crescimento nunca fica abaixo do `WPOOL_COUNT` pedido. **Cotas vivas** são `slots up em /64 distintas`, não processos: `status` termina com `quota slots: 22/24 up in a distinct /64`, e `pool-status.json` publica `quotaSlots` para o dispatcher e o `INICIAR.bat --pool` (que limitam as janelas por isso). Custo medido: ~65 MB por túnel, ~0,6 GB por janela do CLI; 24 janelas ≈ 15 GB.
- **Arranque em ondas (1.12):** `WPOOL_BOOT_PARALLEL` (padrão 4) sobe os slots em processos filhos `-Action start -Slot n`, cada um com o próprio log `pool\boot-slotNN.log`. Um de cada vez, 24 slots com tentativas de 25 s passavam de 10 minutos. O registro de identidades tem orçamento (`WPOOL_REGISTER_PER_MIN`, padrão 8 por minuto, dividido por todos os slots em `pool\register.stamps`) e 4 tentativas com espera crescente: 24 `wgcf register` de uma vez davam 429 em cascata.
- **Ciclo do vigia e `status` com N grande (1.12):** os slots saudáveis são medidos em paralelo (`WPOOL_STATUS_PARALLEL`, padrão 4) por filhos `verify -Slot n`, e o laço do vigia trata só o que não está fresco (é onde ficam as esperas de 8 s e as reconstruções). `status` confia no slot verificado dentro de `WPOOL_HEALTH_SEC` em vez de medir todos em fila. O `verify` registra `ip-drift` e atualiza claim/`egress.json` quando a saída muda sozinha. O painel só é regravado quando um slot muda de estado ou quando tem 10 minutos (antes eram 67 KB a cada 30 s).
- **Mapa de `/64` no painel (1.12):** além das KPIs, a tabela "Faixas /64" mostra uma linha por faixa vista em 72 h: túneis em uso agora, aparições, quanto caíram em menos de 2 min e há quanto tempo foi vista. É a vista que responde "ainda há saída nova?" antes de abrir mais uma janela.
- **Várias janelas de uma vez (2.66):** `INICIAR.bat --pool N [pasta]` aceita N de 1 a **32**, abre em **ondas de 4** (25 s para a primeira, +20 s por onda, 5 s entre as da mesma onda) e corta N nas cotas vivas do pool. Sem pool lido ou sem cota, abre 1 e avisa. Também respeita `WPOOL_MAX` do `config.env` e avisa quando o pedido é cortado. O dispatcher (`multi-dispatcher.ps1 -Pool on -Count N`) faz o mesmo clamp e grava `pool_count_clamped`.
- **Melhor família primeiro (1.5):** cada família tem uma nota dentro da memória de `WPOOL_BURNED_TTL_HOURS` (72 h) (+1 por IP que durou, −1 por queda rápida, o resultado mais recente conta em dobro). O `claim` e a troca instantânea escolhem a maior nota; família desconhecida vale 0.
- **Logs com limite (1.7, 1.16):** `recovery-events.jsonl` passa de 2 MB → as linhas antigas vão para `recovery-events.jsonl.1` (uma geração, sobrescrita) e ficam as 5000 mais novas; `rotation-history.jsonl` faz o mesmo a partir de 1 MB (fica 3000). O append e a rotação usam lock (`<arquivo>.lock`) e troca atômica, então escritores concorrentes (pool, dispatcher, retomada, reset de device) não perdem nem picam linhas; cada corte emite `log-trimmed`. O vigia confere a cada ciclo e o `tidy` também. Outros eventos novos: `pool-exhausted` (gate de rotação), `grow-config-failed` (falha ao persistir o `count`), `reap` e `swap`.
- **Slot em uso (1.7):** trocas que o pool faz sozinho (faixa queimada, dedupe por família) também respeitam claims sem processo dono conhecido (`lease`), não só os de processo vivo.
- **Limpeza (v2.63):** túneis acima da quantidade configurada são parados e apagados no `up`, a menos que uma janela viva ainda os use. A primeira subida mostra o progresso (`pool\up-progress.json`).
- **Limitação:** destino IPv4-only sai pelo IPv4 compartilhado (CGNAT); IP próprio por instância exige IPv6 no destino (`opencode.ai` tem AAAA).

## Como rodar

Ligue em **Definições** (grupo **Pool de túneis**, em inglês *Egress pool*): `WPOOL_ENABLE=1`, `WPOOL_COUNT=4`, `WPOOL_PORT_BASE=42000`, e escolha **WIREGUARD** em *Ligação → Método de ligação*. Para várias janelas, também `MULTI_INSTANCE=1` (*Várias janelas*). Reinicie o launcher: o boot sobe `up` + `daemon` uma vez, com trava em `pool\startup.lock`. Os scripts ficam em `%LOCALAPPDATA%\opencode-infinite\` depois do instalador. Atalhos: `INICIAR.bat --pool` abre direto no pool (força `EGRESS=WIREGUARD`, sem pedir app WireGuard nem `.conf`); `INICIAR.bat pool status|up|down|diagnose|stats|painel` chama o `warp-pool.ps1` sem PowerShell manual.

Na mão:

```powershell
powershell -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\opencode-infinite\warp-pool.ps1" -Action status
powershell ... -File warp-pool.ps1 -Action up -Count 4 -PortBase 42000
powershell ... -File warp-pool.ps1 -Action claim -Instance janela01
powershell ... -File warp-pool.ps1 -Action rotate -Slot 1
powershell ... -File warp-pool.ps1 -Action down
```

Listar todas as ações: `up|status|claim|release|rotate|verify|down|daemon|reap|grow|boot|start|spawn|stats|diagnose|dashboard`. `start -Slot n` é a subida de um slot só, usada pelas ondas do `up` (processo filho). `status` termina com `quota slots: X/Y up in a distinct /64` e mede o que o vigia não verificou dentro de `WPOOL_HEALTH_SEC` em paralelo. `dashboard` grava `pool\dashboard.html` e abre no navegador (`-NoOpen` só grava); o vigia regrava a página quando um slot muda de estado ou quando ela tem 10 minutos. `diagnose` responde a pergunta do século com números: compara quanto duraram as saídas nunca usadas e as reaproveitadas em `rotation-history.jsonl` e dá o veredito `ip` (o limite segue a saída), `time` (segue a conta ou o relógio), `mixed` ou `inconclusive`. `tidy` arquiva cópias antigas da raiz do estado (`config.env.before-*`, `OpenCode Infinite backup *.bat`, `watcher.ps1.before-*`...) em `backup\estado-antigo\` e lista o que ocupa espaço em `backup\`; `tidy -Prune` **apaga** as cópias antigas do banco de chats (`opencode.db`, fica a mais nova) e `.bak` com mais de 14 dias (ficam os 2 mais novos de cada arquivo). `grow` abre mais um túnel (até `-Max`/`WPOOL_MAX`); `spawn -Then boot|daemon` inicia o boot ou o vigia destacado; `stats` mostra o histórico de rotações por faixa `/64`. `-State` aponta a raiz do estado (padrão: `%LOCALAPPDATA%\opencode-infinite`), `-Slot` escolhe o slot no `rotate` e no `down` parcial, `-Instance` identifica a janela no `claim`/`release`. `-Force` no `rotate` gera identidade nova em vez de só reconectar. `-OwnerPid` no `claim` diz qual processo é o dono (padrão: quem chamou o script). `-AllowWarpTunnel` força o `up` com o app WARP conectado mesmo com `WPOOL_ALLOW_WARP_TUNNEL=0`.

Códigos de saída: `0` ok, `2` sem IP novo/distinto, `3` slot ou processo morto, `4` trava ocupada, `6` app WARP em modo túnel e não permitido, `7` nenhum slot livre, `8` pool já no máximo (`WPOOL_MAX`), `9` pool seco (as últimas rotações `quota`/`watcher` não acharam `/64` novo; o `rotate` para sem insistir).

Memória medida (máquina com 63 GB): cada túnel ~28 MB físicos (~65 MB reservados), o Desktop ~1,2 GB (app + serviço), o vigia ~130 MB. Uma janela CLI deve ficar perto de 0,6 GB (estimativa pelo serviço do OpenCode). 8 túneis com 1 Desktop + 7 CLI dão ~6 GB; **24 túneis com 1 Desktop + 23 CLI ficam em ~15 GB**. O limite prático é o Cloudflare (quantas `/64` ele entrega) e a sua internet, não a RAM: medido nesta máquina, 62 `/64` distintas em 1.689 trocas, 39 num único dia.

Pool de CLIs em paralelo:

```powershell
powershell ... -File queue-add.ps1 -Prompt "resuma X"
powershell ... -File multi-dispatcher.ps1 -Pool on -Count 4 -Drain
```

No dispatcher, `auto` desativa o pool se `up=0` (volta ao caminho antigo), `on` exige slots up e aborta se não houver, e `off` mantém o caminho antigo. Cada worker recebe `HTTP_PROXY`/`HTTPS_PROXY` (e `http_proxy`/`https_proxy`) próprios, `NO_PROXY=127.0.0.1,localhost,::1` e `XDG_DATA_HOME`/`XDG_STATE_HOME`/`XDG_CONFIG_HOME`/`XDG_CACHE_HOME` dentro da pasta do worker — um `XDG_*` herdado venceria o `USERPROFILE` isolado. Antes de cada lançamento o dispatcher faz um trace pelo proxy do worker; slot morto é girado uma vez e, se continuar morto, o item espera a próxima volta em vez de sair direto pelo IP da casa. `worker_start` registra `slot`, `ip` e `proxy`.

## Testes

**Automáticos (sem túnel, sem rede):** `powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1`. Confere a sintaxe de todo `.ps1` e dos blocos PowerShell dentro do launcher e testa o `warp-pool.ps1` numa pasta de estado descartável, com o histórico real de 26/11 (`tests\fixtures`): família, regra de queimada, nota, dedupe, troca instantânea, `claim`, painel, limite de log e `tidy`. Não precisa de módulo nenhum. O GitHub Actions (`.github/workflows/testes.yml`) roda os mesmos testes a cada push, no Windows PowerShell 5.1 (e no 7, só como aviso).

**Na mão, com túneis de verdade:**

Use `-State` apontando para `%TEMP%\wpool-teste` (nunca o estado real) e portas altas, ex.: `43500`, para não conflitar com o pool de produção.

Sintaxe antes de qualquer coisa:

```powershell
$e=$null; [System.Management.Automation.Language.Parser]::ParseFile('warp-pool.ps1',[ref]$null,[ref]$e); $e.Count  # esperado: 0
git diff --check   # esperado: EXIT=0
```

Sequência mínima:

```powershell
powershell ... -File warp-pool.ps1 -Action up -Count 2 -PortBase 43500 -State "$env:TEMP\wpool-teste"
powershell ... -File warp-pool.ps1 -Action status -State "$env:TEMP\wpool-teste"
```

Espere uma tabela com 2 slots `up`, IPs IPv6 **distintos**, `warp=on` e, no `pool-status.json`, `up=2`, `distinct=2`, `portBase=43500`.

Depois: `claim -Instance a1` e `claim -Instance a2` devem dar slots/portas distintos. `rotate -Slot 1` (sem `-PortBase`) mantém a porta, troca o IP e faz `claims\a1.json.ip` igualar `slot01\slot.json.ip`; o slot 2 fica intocado. O `status` deve levar segundos, não minutos (o trace tem teto de 8 s por slot).

`down` → portas fechadas, nenhum `wireproxy` do teste vivo e `stop.flag` presente em `pool\`. Limpe `%TEMP%\wpool-teste` no fim.

Dono e reap: rode `claim -Instance a1 -OwnerPid <pid de um processo seu>`; com o dono vivo, `reap` não libera nem com o `at` do claim envelhecido à mão; mate o dono e `reap` libera o claim e o `instances\a1\egress.json`.

Pipe: `powershell ... -Action rotate -Slot 1 -State ... 2>&1 | Out-String` tem que voltar em segundos (na v2.62.0 ficava preso até o `wireproxy` morrer).

Daemon: com `-Action daemon -HealthSec 5` rodando, mate o `wireproxy` de um slot; em ~15 s o slot volta `up` com PID novo (`daemon-restart` em `recovery-events.jsonl`).

Dispatcher: `-DryRun -Pool off` com fila de 1 e de 2 itens deve processar cada id uma vez. Com o pool de teste de pé, `-DryRun -Pool on` deve dar proxy distinto por worker, `NO_PROXY=127.0.0.1,localhost,::1` e `XDG_*` dentro de `instances\instNN\data`.

Se algo falhar, olhe `recovery-events.jsonl`, `pool\pool-status.json` e `instances\egress\slotNN\slot.json` (todos dentro de `-State`).
