# Versões

O que mudou em cada versão do launcher e do `warp-pool.ps1`, da mais nova para a mais antiga.

## v2.67.1

Auditoria do pool WireGuard/WARP (`warp-pool.ps1` 1.16): escrita atômica, locks e transações sob concorrência, rotação/swap/reap/grow sem janelas de corrida, gate de rotação confiável e documentação corrigida.

- **Escrita atômica e locks (`warp-pool.ps1` 1.16):** `Write-Json`/textos gravam em `.tmp` único (pid + guid), UTF-8 sem BOM, com replace/move e retry; acabou o `.tmp` fixo que gerava os erros de "arquivo em uso/inexistente" em `recovery-events.jsonl`. Locks de arquivo por caminho (`<arquivo>.lock`, reentrantes) e de slot em ordem crescente; leitura com retry curto em sharing violation e `Read-LinesShared` para logs. `multi-dispatcher.ps1`, `desktop-resume.ps1` e `device-reset.ps1` passam a append em `recovery-events.jsonl` com o mesmo lock e 3 tentativas.
- **Status, verify e daemon:** medição fora do lock do slot, revalidação de pid/pidStart/ip sob lock e gravação de slot + claim/egress juntos; corrigida a contagem dupla de falha no daemon, o retry sem `Refresh-ClaimIp` em drift, a falta de lock em `Limit-LogFile` e o `Update-Uniqueness` agora trava cada slot.
- **Rotação e swap transacionais:** `Rotate-Slot` vira wrapper com lock sobre `Rotate-SlotLocked`; `Invoke-Rotate` segura um único lock (sem janela) e o swap usa locks dos dois slots em ordem crescente com medição fora deles. IP antigo só é queimado e `ipSince` só é zerado quando a troca obtém saída nova válida; falha mantém IP e `ipSince`. Swap e claim/egress/release/reap só removem ou movem o que ainda corresponde ao snapshot, e o `reap` queima o IP como `used` nos dois laços. `Use-Manual` define `identity=manual`; `Write-RunConf` normaliza antes de persistir e grava atômico; cooldown de rotação automática fica em `slot.json` (`lastSelfRotateAt`).
- **Queimados, exaustão e gate:** `Test-IpBurnedInSlot` centraliza a checagem por `/64`, `Add-Burned` deduplica por chave mantendo o menor `until` e `Get-BurnedIps` deduplica. `Test-PoolExhausted` vira diagnóstico (não conclui exaustão por histórico; `exhausted=false`, `available64` = `/64` up utilizáveis, `nextFreeAt` = menor `until` de quota viva) e o gate fica só em `Test-RotateDry`, que lê o histórico inteiro, aceita linhas legadas sem `reason`/vazias, ignora malformadas e valida `ok`, prefixos, família e queimados.
- **Famílias e calendário:** `Import-FamilyHistory` aceita linha legada e `reason=""` como quota/watcher; `Add-FamilyOutcome` roda sob lock com prune/TTL e gravação atômica; histórico e calendário leem por `Read-LinesShared`.
- **Grow, spawn e logs:** `Invoke-Grow` só persiste `count` em `pool-config.json` depois que o slot sobe (restaura estado em falha e emite `grow-config-failed`); spawn e reload usam `Get-PoolChildArgs` com todos os parâmetros; log de boot em `pool\boot-slotNN.log`; `Limit-LogFile` usa lock, troca atômica, sobrescreve `.1` (uma geração) e emite `log-trimmed` depois de soltar o lock.
- **Docs e testes:** `docs/pool.md` documenta exit 9, `boot-slotNN.log`, `.1` sobrescrito, locks e eventos novos. A suíte cobre escrita/lock concorrente entre processos, `Limit-LogFile` concorrente, `Test-RotateDry`, rotação falha/sucesso, swap atômico/recusa, reap com `used`, grow em falha, args de filhos e famílias legadas: 285 verificações, 0 falhas.

## v2.67.0

Agentes do orquestrador completos para a V2 do OpenCode: cada um com modelo, limite de passos e contenção de ferramentas, mais dois subagentes novos e um guia para agentes no repositório. No pool, queima por motivo com TTL próprio, calendário de quota, parada por exaustão, gate empírico de rotação e múltiplos `.conf` WireGuard por slot.

- **Modelos explícitos no frontmatter**: primários (`orchestrator`, `ask`, `debug`) em `opencode/deepseek-v4.1-flash-free#max`; subagentes (`builder`, `tester`, `reviewer`, `researcher`, `reverser`, `architect`, `optimizer`) em `opencode/deepseek-v4.1-flash-free#max`.
- **Dois subagentes novos**: `architect` (avalia arquitetura, tradeoffs e desenho sem alterar arquivos) e `optimizer` (mede gargalos e propõe otimização com ganho verificável). Ambos são read-only e entram na matriz e nas permissões `subagent` do `orchestrator`.
- **`steps` por agente**: `builder` 12, `tester` 8, `reviewer` 6, `researcher` 6, `reverser` 10, `architect`/`optimizer` 8, `ask` 8, `debug` 24, para limitar laços improdutivos.
- **Contenção de MCP pesado por agente**: `orchestrator`, `ask` e os subagentes negam `rea_*`, `openmotion_*`, `windows-mcp_*` e `browse_*`; `researcher` mantém `browse`, `reverser` mantém `rea`, `debug` mantém `browse` e `windows-mcp`. Os modos nativos `build` e `plan` mantêm tudo.
- **Regra de bolso**: pergunta conceitual ou resposta curta não monta pipeline; `AGENTS.md` do repositório é a baseline obrigatória de aceite.
- **`AGENTS.md`** na raiz: mapa de pastas, comandos de teste, convenções de encoding/line ending/PowerShell 5.1 e regras dos agentes e do release.
- **Queima por motivo (`warp-pool.ps1`)**: o `burned[]` de cada slot guarda `reason`; `quota` (limite grátis) usa `WPOOL_QUOTA_TTL_HOURS` (padrão 6 h, faixa 1–168; `auto` segue o TTL global do `quota-calendar.json` com 8+ amostras, senão 6 h) e `dead`/`used`/`swap` mantêm `WPOOL_BURNED_TTL_HOURS` (72 h). O `rotate` e o `swap` por `quota`/`watcher` queimam como `quota`; os demais como `dead`. Entrada repetida só encurta o `until`, nunca alonga.
- **Calendário de quota**: `pool\quota-calendar.json` mede no `rotation-history.jsonl` o intervalo entre o hit de quota e o revive (P10, mediana, mín., máx., hits e censurados) por `/64` e no global; o daemon o monta no arranque e recalcula a cada +50 linhas do histórico. `pool-status.json` publica `quotaTtlHours` e `quotaSamples`; `stats` e `diagnose` mostram o TTL aprendido e as estatísticas por faixa.
- **Exaustão do pool**: `Test-PoolExhausted` conta os `/64` disponíveis (up, distintos, fora de `burned[]` e de família queimada) e a próxima quota livre (`nextFreeAt`); sem `/64` livre e sem quota viva (`all-burned`) ou com a próxima quota além de `WPOOL_EXHAUST_HORIZON_MIN` (padrão 45 min, faixa 1–1440; `next-too-far`), marca `exhausted`. `pool-status.json` publica `exhausted`, `nextFreeAt` e `available64`; `status` e `diagnose` exibem a linha de exaustão.
- **Gate empírico de rotação**: `Test-RotateDry` olha as últimas `WPOOL_ROTATE_DRY_TRIES` (padrão 4, faixa 1–20) rotações de `quota`/`watcher` dentro de `WPOOL_ROTATE_DRY_MIN` (padrão 30 min, faixa 1–1440); se todas voltaram sem `/64` novo (falha, mesmo `/64` ou família queimada), o `rotate` para com exit 9 e grava `pool-exhausted`, em vez de tentar para sempre; uma saída fresca limpa o veredito e `boot`/`swap`/reaper não passam pelo gate.
- **Múltiplos `.conf` WireGuard por slot**: `WPOOL_WG_DIR` aceita `slotNN.conf` e `slotNN.<tag>.conf` (base primeiro, extras ordenados); `use-manual` e o rotate ciclam pelos candidatos e gravam `wgFile`/`wgCandidates` no slot; `.conf` duplicado entre slots é recusado (evento `wg-duplicate`; `up` retorna 3); `pool-status.json` publica `manualSlots` e `stats` mostra `WgFile`/`WgCandidates`.
- **Teto do pool pelo config**: `WPOOL_MAX` no `warp-pool.ps1` passa a ser lido por `CfgVal`, então o `config.json` vence a env `WPOOL_MAX` herdada do launcher (env só como fallback) e um launcher antigo não sobe o teto de volta.
- **`OpenCode Infinite.bat`**: tetos de `WPOOL_COUNT` e `WPOOL_MAX` sobem de 16 para 32; as chamadas ao `warp-pool.ps1` passam a usar `-File ... -Action ...`, propagando os exit codes reais (2 sem IP novo, 7 pool cheio, 9 exausto) em vez de achatá-los em 1 com `-Command "& ..."`, e o rotate captura o código em `OC_WPRC`. Valores vazios de `-Reason`/`-Cause`/`-Source`/`-Matched` ganham padrões (`watcher`/`other`/`launcher`/`unknown`) para não deslocar parâmetros, e o exit 9 vai para o novo caminho `:pool_exhausted`, que preserva a sessão sem cair em verify/release. Definições ganharam `WPOOL_QUOTA_TTL_HOURS`, `WPOOL_EXHAUST_HORIZON_MIN`, `WPOOL_ROTATE_DRY_MIN`, `WPOOL_ROTATE_DRY_TRIES` e `WPOOL_WG_DIR`.
- **`multi-dispatcher.ps1`**: `Invoke-PoolScript` repassa `-Reason` e `-Source`; o rotate por quota do worker passa a chamar com `-Reason 'quota' -Source 'egress'`.
- **Testes**: verificação de frontmatter V2, modelos, `steps`, ausência de campos legados e permissões MCP por agente em `orchestrator\agents\`; o `README` do orquestrador cobre os novos agentes; checks novos para o pool (5 chaves no schema, queima por motivo, calendário de quota, exaustão, gate empírico, launcher com `-File`/exit 9/`:pool_exhausted` e WireGuard multi-`.conf`). 247 verificações, 0 falhas.

## v2.66.2

Agora o `INICIAR-POOL.bat` abre as janelas **depois** de o pool ter cotas, e o `up` obedece o `WPOOL_COUNT` do config.

- **`INICIAR-POOL.bat` sobe o pool primeiro**: a janela principal chamava `INICIAR.bat --pool` e só esperava 25 s, enquanto o pool leva ~2 min para subir. A primeira janela fazia `claim`, não achava slot e caía no egress direto — o pool ficava de enfeite. Agora ele sobe os túneis, espera `quotaSlots >= 1` (até 3 min) e só então abre as janelas, limitadas às `/64` vivas. Se o pool já está de pé, não repete a subida.
- **`warp-pool.ps1` 1.13**: `up` e `boot` leem o número de slots do `config.env`/`config.json`, não do `pool-config.json` gravado por uma subida anterior. Antes, um `pool-config.json` de uma execução com 24 slots continuava forçando 24 depois de o config ser reduzido — e a única saída era apagar o arquivo na mão. `status`, `rotate`, `down`, `verify` e o daemon continuam usando o persistido.
- **`verify` confirma antes de chamar de degradado**: um trace perdido num túnel vivo é caminho lento, não slot morto. O daemon já confirmava; o `verify` agora faz o mesmo antes de gravar `degraded`. Sem isso o `quotaSlots` publicava 1 cota onde havia 2 slots passando tráfego, e o `INICIAR-POOL` abria menos janelas do que o pool servia.
- **Testes**: verificação de que o `up` ignora o count persistido. 166 verificações, 0 falhas.

## v2.66.1

Corrige o que a escala de 24 expôs na máquina: o pool ignorava o `config.env` e o `INICIAR-POOL.bat` desistia de abrir as janelas quando o pool ainda não tinha subido.

- **`POOL.bat` lê o config, não a env do launcher**: um launcher aberto exporta `WPOOL_*` para os filhos, e esses valores vencem o `config.env`. Rodar o `POOL.bat` de dentro dele subia `WPOOL_COUNT`/`WPOOL_MAX` antigos (16/16, 24/32) mesmo depois de o config ser reduzido. O `POOL.bat` agora limpa as chaves `WPOOL_*` herdadas antes de chamar o `warp-pool.ps1`.
- **`INICIAR-POOL.bat` não força 1 janela sem cota**: quando `quotaSlots` era 0 (pool ainda subindo), ele abria uma janela só e saía. Agora mantém o número pedido, avisa que o pool sobe em seguida e aponta o `POOL.bat status` para acompanhar.
- **Teste determinístico**: o `run-tests.ps1` limpa `WPOOL_*`/`POOL_*` do ambiente antes de rodar; sem isso o teste do teto lia `WPOOL_MAX=16` do launcher e falhava. 165 verificações, 0 falhas.

## v2.66.0

Destrava a escala do pool: **24 túneis vivos** (teto 32) em vez de 4 a 8, com o custo real de arranque e de ciclo tratado. O plano veio do que a máquina já mostrou: 63 GB de RAM, 7950X3D, 683 identidades `wgcf` criadas e 62 `/64` distintas em 1.689 trocas, 39 delas num único dia. Nada disso era usado porque quatro travas no código paravam em 8.

- **Teto do pool virou configuração** (`warp-pool.ps1` 1.12): era um `16` fixo na linha 133. Agora `WPOOL_MAX_HARD` (padrão **32**, máximo 64) limita `WPOOL_COUNT`/`WPOOL_MAX`, e `up` respeita o teto. O teto de crescimento nunca fica abaixo do `WPOOL_COUNT` pedido — com `WPOOL_COUNT=24` e `WPOOL_MAX` velho em 8, o pool subia 8 e empilhava as outras 16 janelas na mesma saída. `WPOOL_PORT_BASE` passou a ser validado contra 65535 (base 42000 cabe 23.535 slots).
- **Arranque em ondas** (`WPOOL_BOOT_PARALLEL`, padrão 4): 24 slots um de cada vez, 25 s por tentativa, levavam 10 minutos. Os slots são arquivos independentes atrás de um lock por slot, então sobem em processos filhos `-Action start -Slot n`; cada filho faz exatamente o que o caminho antigo fazia e escreve o próprio log `pool\slotNN.log`.
- **Identidades com ritmo** (`WPOOL_REGISTER_PER_MIN`, padrão 8): 24 registros `wgcf` de uma vez davam 429 em cascata e o slot falhava sem perfil. O orçamento é compartilhado por todos os slots (`pool\register.stamps`, sob o lock do pool), as tentativas passaram de 2 para 4 com espera crescente, e identidade já existente não gasta orçamento.
- **`status` responde em segundos**: confia no slot que o vigia verificou dentro de `WPOOL_HEALTH_SEC` e mede o resto em paralelo (`WPOOL_STATUS_PARALLEL`, padrão 4) por processos filhos `verify -Slot n`. Antes media 24 slots em fila, 8 s de espera em cada slot morto. A saída ganhou a linha que importa: **`quota slots: 22/24 up in a distinct /64`** — o número de cotas paralelas reais, não de processos.
- **Ciclo do vigia não cresce com N**: os slots saudáveis são medidos em paralelo antes do laço, que passa a tratar só o que não está fresco (é onde ficam as esperas de 8 s e as reconstruções). O painel só é regravado quando um slot muda de estado ou quando o arquivo tem 10 minutos — antes eram 67 KB de histórico a cada 30 s.
- **O `verify` também registra `ip-drift`**: quem mede o slot atualiza `claim` e `egress.json` quando a saída muda sozinha, então o Desktop nunca fica com um IP velho só porque quem mediu foi um processo filho.
- **Painel com o mapa de `/64`**: nova KPI de cotas vivas e a tabela "Faixas /64 (a cota segue a faixa, não o endereço)": uma linha por `/64` vista em 72 h, com túneis em uso, aparições, quanto caíram em menos de 2 min e há quanto tempo foi vista. É a vista que diz se ainda há saída nova antes de abrir mais uma janela.
- **`INICIAR-POOL.bat 24 [pasta]`**: aceita 1 a 32 janelas, abre em **ondas de 4** (25 s para a primeira, +20 s por onda, 5 s entre as da mesma onda) e limita o número pelas **cotas vivas** (`quotaSlots`), não pelos processos. Sem pool lido, ou sem cota, abre 1 e avisa. Também respeita `WPOOL_MAX` do `config.env`.
- **O dispatcher para de empilhar janelas na mesma `/64`**: `multi-dispatcher.ps1 -Pool on` clampa `-Count` em `quotaSlots` e grava `pool_count_clamped` quando precisa cortar. 24 workers em 12 cotas eram 12 janelas dividindo o mesmo limite.
- Definições ganharam `WPOOL_MAX_HARD`, `WPOOL_REGISTER_PER_MIN`, `WPOOL_BOOT_PARALLEL` e `WPOOL_STATUS_PARALLEL`, com as descrições traduzidas nos 7 idiomas. 165 verificações no `tests\run-tests.ps1`.

## v2.65.0

Reúne o que estava em desenvolvimento desde a 2.64.0, mais a rodada de 15/12 (rotação por `/64`, causa na rotação, contagem de limites seguidos e `diagnose`):

- **A rotação segue o `/64`, não o endereço** (`warp-pool.ps1` 1.11). Medido no `rotation-history.jsonl` em 15/12 (1682 trocas): uma saída que nunca tinha sido usada bateu o limite em menos de 60 s em 2 de 270 (0,7%); uma saída já usada, em 197 de 1409 (14%). O limite acompanha o prefixo, então `WPOOL_DEDUPE_PREFIX` passa a **64** por padrão: um `rotate` que só muda o sufixo dentro de uma `/64` que já serviu é recusado (conta em `same64` e vira evento `same64-refused`), e dois slots na mesma `/64` contam como o mesmo IP (`status` marca `degraded`). Um `0` gravado por uma configuração antiga também vale 64; `128` mantém a comparação pelo endereço completo.
- **A rotação diz o que a causou, no console e no histórico.** O marcador do vigia virou `HIT|origem|motivo|linha`; a retomada do Desktop grava `HIT|resume-api|quota|...` e a leitura do log grava `HIT|log|...`. O launcher leva isso ao pool como `-Cause/-Source/-Matched/-Streak`, o `rotation-history.jsonl` guarda `cause/source/matched/streak/same64` e o console mostra `[limite] causa=... padrão=... origem=... seguidas=... saída=...`. Antes, uma retomada que caía de novo no limite aparecia no log como culpa do vigia, e o motivo só existia dentro do `launcher.log`.
- **Limites seguidos sobrevivem ao reinício** (`quota_streak.txt`, expira em 30 min): a contagem é lida no início de cada troca e incrementada para toda a classe de limite (`WHY=quota`, `watcher`, `ratelimit`). Antes, `:resume_api_ok` e a retomada do CLI zeravam a contagem a cada envio aceito, então nenhuma sequência passava de 1 e o limite por IP nunca era reconhecido como tal.
- **`warp-pool.ps1 -Action diagnose`:** compara quanto duraram as saídas novas e as reaproveitadas e dá o veredito `ip` (o limite segue a saída), `time` (segue o tempo ou a conta) ou `mixed`/`inconclusive`.
- **`INICIAR-POOL.bat 4` abre 4 janelas de uma vez**, uma a cada 25 s, cada uma no seu túnel (1 a 8). Medido em 02/12: o pool tinha 4 túneis de pé, mas só 1 trabalhava; os outros 3 ficavam de reserva.
- **Janela nova não troca de IP à toa** (`warp-pool.ps1` 1.10): o slot que a janela pega fica como está quando está fresco (família boa, IP que ninguém usou). Medido em 02/12: cada janela perdia 5 a 60 s nessa troca, e uma delas saiu de uma família boa (`3cd::61`) para uma queimada (`243c::39c`). Slot ruim no arranque vai primeiro para uma reserva boa, também em janela de terminal.
- **IP usado não é entregue como novo:** quando uma janela fecha, o IP que ela usou vai para o `burned[]` do slot, e o vigia o troca antes da próxima janela.
- **Correção: túnel que morre na troca não deixa a janela parada.** Ela devolve o slot e pega outro (ou pede mais um); na segunda falha sai pelo WARP. Antes parava em "Não há ficheiros .conf ... Continuar em direto?" (visto em 02/12 às 13:44). Um `claim` que falha por outro motivo é tentado mais uma vez e o código de saída fica no log.
- **Correção: `INICIAR-POOL.bat` não achava o `desktop-resume.ps1`.** O `shift` da leitura dos argumentos (`--pool`, `--warp`...) também desloca o `%0`, então o `%~dp0` passava a apontar para a pasta atual e a retomada pelo Desktop caía no caminho de terminal. O launcher agora guarda a própria pasta (`OCI_DIR`) antes de ler os argumentos.
- **Memória de faixa queimada: 72 h** (era 24). Medido em 27/11: a faixa `2a09:bac1:*:36a8::39c`, queimada em 26/11 às 08:50, foi esquecida às 08:50 do dia seguinte, e a troca instantânea das 09:50 voltou direto para ela.
- **O vigia do pool se atualiza sozinho:** quando o `INICIAR.bat` copia um `warp-pool.ps1` novo, o vigia em execução percebe, sai e sobe a versão nova (antes ficava com o código antigo até reiniciar o PC). `warp-pool.ps1` 1.9.
- **Túnel reaberto pelo vigia também foge de faixa queimada** (`warp-pool.ps1` 1.9.1): em 27/11 09:57 um túnel livre que perdeu a conexão voltou em `36a8::39c`. Se só uma faixa queimada responder, o túnel volta assim mesmo e é trocado depois.
- Primeira retomada invisível no terminal num limite de verdade (27/11 09:50): 6 permissões aprovadas sozinho, resposta concluída em 75 s.
- **Retomada invisível nas janelas de terminal:** em vez de `opencode run` (que grava uma mensagem de usuário), o `resume-runner.ps1` sobe um servidor privado (`opencode serve`, com o proxy do túnel e senha gerada na hora), troca o modelo da conversa se for preciso, manda a retomada como mensagem *synthetic*, aprova permissões sozinho quando o `--auto` está ligado, espera a resposta terminar e encerra o servidor. Testado no OpenCode 2.3.2: a resposta termina em ~2 s e nenhuma mensagem de usuário fica no chat. Se o servidor não subir ou a conversa não existir, volta para o `opencode run` visível sem mandar nada antes.

## v2.64.0

Primeira versão publicada como release, com `SHA256SUMS`. Reúne tudo desde a 2.63.1:

- **Retomada invisível no Desktop:** depois da troca de IP, a IA recebe uma instrução oculta (mensagem *synthetic* do OpenCode oficial, sem `description`, que o Desktop não mostra) e continua de onde parou. Sem rota sintética, volta sozinho para a mensagem normal. Opção *Retomada invisível* em Definições → Sessão (ligada); vale com o modo de retomada *continue*. A checagem de envio repetido também enxerga a mensagem oculta.
- **Releases com `SHA256SUMS`:** ZIP versionado e checksums publicados pelo GitHub Actions a cada tag `v*`.
- **Pool de túneis:** família de IP estreita, troca de túnel em faixa queimada, um túnel por família, troca instantânea, melhor família primeiro, painel com gráficos, `stats` por túnel, `tidy`, logs com limite (`warp-pool.ps1` 1.4 a 1.8).
- **Uso:** `INICIAR-POOL.bat` e `--pool`, instalador que liga o pool, README para o usuário, comparação com o original, traduções sincronizadas pelo `INICIAR.bat`.
- **Qualidade:** testes automáticos e GitHub Actions.

## warp-pool.ps1 1.8
- **Gráficos no painel:** cada troca dos últimos 7 dias (quanto o IP antigo durou; vermelho = limite em menos de 2 min, verde = 5 min ou mais, quadrado = troca instantânea) e a duração mediana por família. SVG dentro da página, sem biblioteca, segue o tema claro/escuro.
- **`stats`** começa pela tabela dos túneis de agora com família, nota e queimada.
- **Traduções:** as opções novas do pool e o aviso do `--pool` em português (`langs\pt.json`); o `INICIAR.bat` passa a copiar as traduções para a instalação (antes só o `INSTALAR.bat` copiava).
- `warp-pool.ps1` só com ASCII (o PowerShell 5.1 lê `.ps1` sem BOM como ANSI e quebrava os acentos); um teste garante isso. 72 verificações no total.

## warp-pool.ps1 1.7
- **Testes automáticos** (`tests\run-tests.ps1`, sem dependências) e **GitHub Actions**.
- **Logs com limite** (`recovery-events.jsonl` 2 MB, `rotation-history.jsonl` 1 MB; o excesso vai para `.1`).
- **`-Action tidy`** / `POOL.bat` → **L**: arquiva cópias antigas da pasta de estado; `-Prune` apaga cópias antigas do banco de chats e `.bak` velhos.
- Correção: trocas automáticas não mexem mais em slot com claim `lease`.

## warp-pool.ps1 1.6
- **Painel:** `-Action dashboard` (ou `POOL.bat` → 9) gera `pool\dashboard.html` com túneis (IP, família, nota, estado, janela), famílias por nota, últimas trocas (quanto cada IP durou, troca instantânea ou não) e eventos. O vigia regrava a página a cada ciclo e ela recarrega a cada 30 s. Tema claro e escuro.
- **Atalho direto:** `INICIAR-POOL.bat` e a opção `--pool` do launcher abrem no caminho 2-5-1 sem menus. Com o pool desligado, avisa e não abre.
- `POOL.bat` ganhou **8 - stats** e **9 - painel** (também `POOL.bat stats` e `POOL.bat painel`).

## warp-pool.ps1 1.5
- **Troca instantânea:** no limite, a janela Desktop pula na hora para um túnel livre já verificado numa família boa; o túnel antigo gira em segundo plano. `WPOOL_FAST_SWAP=0` desliga.
- **Melhor família primeiro:** `claim` e troca instantânea escolhem a família com melhor histórico; túnel livre com o IP no próprio `burned[]` vai para o fim da fila.
- Duas opções novas no menu Definições → Pool de túneis: *One tunnel per IP family* e *Instant swap on limit*.

## warp-pool.ps1 1.4
- Família de IP estreita (`h1:h2:*:h4::sufixo`), túnel livre em família queimada é trocado no `up` e pelo vigia, e os túneis livres ficam em famílias diferentes. `WPOOL_FAMILY_DEDUPE=0` volta ao comportamento antigo de dedupe.

## Launcher v2.63.1
- **Loop de 10 s no limite corrigido:** o pool aprende quais famílias de IP do WARP já chegam com o limite estourado (ex.: `2a09:bac1:…:36a8`) e não troca mais para elas; a troca desiste de um IP ruim em 2 medições em vez de esperar 20 s. `warp-pool.ps1` 1.3.

## Launcher v2.63.0
Pool WPOOL (`warp-pool.ps1` 1.2), as 8 correções do plano de revisão:

- **Várias janelas, vários IPs de verdade:** janela CLI do pool usa `--standalone` (servidor próprio) e não reinicia mais o serviço compartilhado; o Desktop fica com ele.
- **Desktop único:** uma segunda janela em modo Desktop vira CLI, com aviso, em vez de reaproveitar o app da outra janela (e o IP dela).
- **5ª janela nunca sai direto:** pede mais um túnel (`grow`, até `WPOOL_MAX`), espera ~1 min e, se não houver, usa o WARP.
- **Vigia destacado:** fechar a janela que subiu o pool não mata mais o vigia (`spawn -Then boot`).
- **Fila não perde pedidos:** worker sem túnel tenta de novo e o pedido fica na fila.
- **Checagem no `opencode.ai`** em vez de `www.cloudflare.com`.
- **Medição do limite por faixa:** `rotation-history.jsonl`, `-Action stats` e a opção `WPOOL_DEDUPE_PREFIX=64`.
- **Detecção do app WARP corrigida:** só o modo túnel conta como conflito; o modo proxy é sempre compatível.
- **Tradução** das opções do pool para português, limpeza de túneis extras e progresso na primeira subida.

## Launcher v2.62.1
Correções do pool WPOOL (`warp-pool.ps1` 1.1), medidas nesta máquina antes e depois:

- **Claim não expira mais com a janela viva:** na 2.62.0 o `reap` do daemon liberava todo claim depois de `WPOOL_LEASE_MIN` (15 min), mesmo em uso, e outra janela podia pegar o mesmo slot e o mesmo IP. Agora o dono é o processo da janela/dispatcher e só sai quando ele fecha.
- **Detecção do app WARP:** o `warp-cli` atual escreve `Status update: Connected`, que a 2.62.0 não reconhecia. Nova chave `WPOOL_ALLOW_WARP_TUNNEL` (padrão 1) decide se o pool roda por dentro do app.
- **Slots não morrem mais em cadeia:** o daemon reiniciava um slot sem parar o `wireproxy` antigo e sem o lock do slot, e dois `up` ao mesmo tempo registravam identidades por cima um do outro. Agora há `up.lock`, lock por slot, parada antes de subir, checagem de porta e só um restart depois de duas falhas seguidas.
- **`wireproxy` destacado:** o dispatcher não trava mais no `rotate` (handle herdado pelo pipe) e fechar a janela que subiu o pool não derruba os slots.
- **Rotate respeita `burned[]`**, colisão de IP gira o slot de verdade (antes só marcava `degraded`), e `instances\<instância>\egress.json` existe como no plano.
- **Launcher:** rotate sem IP novo mantém o slot da janela (antes caía no caminho antigo sem `.conf` e perguntava "continuar direto?"); o boot para de esperar assim que o `up` falha (`pool\up.rc`); o daemon também sobe quando o `up` termina com colisão ou sem slot.
- **Dispatcher:** `XDG_*` e proxy em minúsculas por worker, `::1` no `NO_PROXY`, trace pelo proxy antes de lançar, `slot`/`ip` no `worker_start`.
- **`PersistentKeepalive = 25`** nos perfis do pool.
- **Túnel travado reabre rápido e em outro endpoint:** às vezes o Cloudflare para de responder ao handshake de um slot por alguns minutos (medido: a mesma identidade responde em outros endpoints). O vigia confirma a falha na hora (segunda medição 3 s depois) e reabre o slot no próximo endpoint da lista (`162.159.192.1:2408`, `188.114.97.1:2408`, `162.159.195.1:2408`, `162.159.192.1:4500`, `188.114.96.1:500`). Antes, a janela ficava ~1 min pendurada até levar `ECONNRESET`. O endpoint atual aparece em `slotNN\slot.json` (`endpoint`).

## Launcher v2.62.0
O pool de egress WARP passou a fazer parte do launcher (os comentários do código usam `v2.62`):

- **Pool de egress WARP por slot:** cada janela sai pelo seu próprio túnel, com proxy local e saída IPv6 própria — o IPv4 free do WARP é CGNAT compartilhado, então o IPv6 é o que distingue os slots.
- **Chaves `WPOOL_*` no Settings:** `WPOOL_ENABLE`, `WPOOL_COUNT`, portas, lease e health check configuráveis pela interface; com o pool habilitado, ele sobe automaticamente no boot do launcher.
- **Claim / rotate / release por janela:** cada instância faz claim, rotação e release apenas do seu slot, sem lock global; o fechamento libera o slot; uma claim órfã pode ser limpa com warp-pool.ps1 -Action reap depois do lease.
- **`multi-dispatcher.ps1` com proxy por worker** e opção `-Pool on|off|auto` para escolher se cada worker usa o pool.
- **Correção da fila com 1 item:** o dispatcher não travava mais quando a fila tinha um único item.
- **Correção do claim após rotação:** depois da rotação, a janela passa a usar o novo IP/porta do seu slot em vez do claim antigo.

## Launcher v2.61.0
Correções trazidas do projeto original (até a 2.60.28), sem mexer nas nossas personalizações:

- **Checagem de TLS antes de abrir:** se o IP novo passa no teste do WARP mas o opencode.ai recusa a conexão segura ("SSL handshake failed"), troca de IP em vez de abrir num chat que vai cair. Esse erro no log também passa a disparar a troca.
- **Esperas com `ping` em vez de `timeout`:** o `timeout` aborta sem teclado ligado e podia matar uma troca de IP automática.
- **Loop ao sair** quando existe `config.json`.
- **Retomada mais segura:** só confia no resultado do ajudante do chat quando ele terminou sem erro.
- **Serviço do WARP checado pelo PowerShell**, o que funciona em qualquer idioma do Windows.
- **Banco de chats incompatível** é renomeado para `opencode.db.incompatible-*` (nunca apagado) e o OpenCode abre limpo.
- Pequenas correções: aspas do `%PSX%`, IP lido dentro de bloco, aviso quando o modo Auto falha de forma inesperada, variáveis de ambiente ausentes.

- **Limite grátis troca o IP sozinho já na primeira instalação:** antes, sem um `patterns.conf` pronto, o launcher criava um que só perguntava.

A versão subiu para **2.61.0**, acima de qualquer 2.60.x do original, para um `.bat` deles não substituir a cópia instalada por ser "mais novo".
