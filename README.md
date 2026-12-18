<div align="center">

# ♾️ OpenInfinite Code

**OpenCode sem parar no limite grátis.**
Bateu o limite? O IP é trocado sozinho e o chat continua no mesmo ponto, sem você fazer nada.

![Windows](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6?logo=windows&logoColor=white)
![OpenCode](https://img.shields.io/badge/OpenCode-Desktop%20%2B%20CLI-111111)
![Modelo](https://img.shields.io/badge/modelo-DeepSeek%20V4.1%20Flash%20(max)-4D6BFE)
![WARP](https://img.shields.io/badge/egress-Cloudflare%20WARP-F38020?logo=cloudflare&logoColor=white)
![Licença](https://img.shields.io/badge/licen%C3%A7a-GPL--3.0-blue)

</div>

---

## 💡 Como funciona, em 30 segundos

- O OpenCode tem modelos grátis, mas com um **limite de mensagens por IP**. Quando ele chega, aparece *"You've used today's free messages"*.
- O OpenInfinite Code fica de olho nisso. Quando o limite chega, ele **troca o IP** (pelo Cloudflare WARP, de graça) e o **mesmo chat continua sozinho**, de forma invisível: a IA recebe uma instrução oculta para continuar de onde parou, e nenhuma mensagem aparece na conversa (no Desktop e nas janelas de terminal).
- Só o OpenCode passa pelo IP trocado. O navegador e o resto do PC continuam na sua conexão normal.

> [!NOTE]
> Isso funciona porque hoje o limite é contado **por IP**. Se um dia o OpenCode passar a contar por conta, trocar de IP não ajuda mais.

---

## 🧭 WARP ou pool de túneis? Qual usar

Há dois jeitos de trocar o IP. O instalador pergunta qual você quer, e dá para mudar depois.

| | **Pool de túneis** *(recomendado)* | **WARP simples** |
|---|---|---|
| Para quem | Quer **várias conversas ao mesmo tempo**, ou só quer a troca mais rápida | Usa **uma conversa por vez** |
| IPs | Cada janela tem o **próprio IP** (padrão 4 túneis; até 32 configurados) | Um IP só, para o OpenCode inteiro |
| Quando o limite chega | Só a janela que bateu troca. A janela do Desktop pula **na hora** para um túnel reserva já testado | Troca o IP de tudo; leva de alguns segundos a ~1 min |
| Faixas de IP "queimadas" | Aprende quais faixas do WARP voltam ao limite em segundos e foge delas | Pode cair de novo numa faixa ruim |
| Troca que "não conta" | Recusa um IP que só muda o fim dentro da **mesma faixa `/64`** já usada: é a faixa que o limite segue | Pode receber um IP novo dentro da mesma faixa |
| Precisa instalar algo a mais? | Não. Na primeira vez baixa sozinho o `wgcf` e o `wireproxy` (~2 min) | Não |
| Como abrir | `INICIAR.bat --pool` (direto) ou `INICIAR.bat` → **2 - 5 - 1** | `INICIAR.bat` → **2 - 1 - 1** |
| Várias janelas | `INICIAR.bat --pool 24` abre em ondas de 4, limitado pelas cotas vivas (`/64` distintas) e por `WPOOL_MAX` (padrão 8; até 32) | — |

> [!TIP]
> No menu do launcher o pool aparece com o nome **WIREGUARD** (opção 5). É o mesmo WARP da Cloudflare, mas com vários túneis WireGuard próprios em vez do app. O pool **não precisa do app WireGuard nem de arquivos `.conf`**; `INICIAR.bat --pool` já força o pool.

**Medido em 15/12, em 1.682 trocas:** um IP nunca usado bateu o limite em menos de 60 s em 2 casos (0,7%); um IP já usado, em 197 (14%). O limite acompanha o **prefixo `/64`**, não o endereço — por isso o pool agora recusa a troca que fica na mesma faixa e escalona para outra identidade. Quer conferir na sua máquina? `INICIAR.bat pool diagnose` compara as saídas novas com as reaproveitadas e dá o veredito: `ip` (trocar resolve), `time` (o limite é da conta/relógio e trocar não resolve) ou `mixed`.

O launcher também tem **Tor**, **proxies HTTP grátis** e **VPN Gate**. Use só se o WARP não funcionar na sua rede: são mais lentos ou menos estáveis, e o VPN Gate pede administrador.

### Quantos túneis? (v2.66)

O padrão continua 4 túneis para uma instalação nova. Para uso pesado, **24 túneis vivos com teto 32** — medido nesta máquina (7950X3D, 63 GB): 683 identidades `wgcf` e 62 `/64` distintas em 1.689 trocas, 39 delas num único dia, sem reclamação da Cloudflare. Custo: ~65 MB por túnel e ~0,6 GB por janela do CLI (24 janelas ≈ 15 GB).

```
INICIAR.bat pool up 24   sobe 24 tuneis (ondas de 4; respeita WPOOL_MAX_HARD)
INICIAR.bat pool status  termina com "quota slots: 22/24 up in a distinct /64"
INICIAR.bat --pool 24    abre 24 janelas, limitado por WPOOL_MAX e pelas cotas vivas
```

Para mudar de vez, em Definições → *Egress pool*: **Tunnels in the pool** = 24, **Most tunnels** = 32. O `WPOOL_COUNT` é quantos túneis sobem no arranque; o `WPOOL_MAX` é o teto de crescimento automático e o limite de janelas do `INICIAR.bat --pool` (se pedir 24 com teto 8, ele abre 8 e avisa). Já `INICIAR.bat pool up 24` sobe os 24 túneis pedidos (até `WPOOL_MAX_HARD`), porque o `up` com contagem explícita eleva o teto até o pedido.

Duas janelas na mesma `/64` dividem o mesmo limite, então o número que conta é **cotas vivas**, não processos. É isso que `INICIAR.bat pool status`, o dispatcher e o `INICIAR.bat --pool` usam para decidir quantas janelas cabem.

---

## 🆚 Este projeto ou o OpenCode Infinite original?

Este projeto nasceu do [OpenCode Infinite](https://gitlab.com/jekooo/opencode-infinite) e traz as correções do launcher dele até a versão mais recente (**2.60.28**). A diferença é o caminho: o original apostou num **app Desktop próprio** (um OpenCode modificado), e este aposta no **launcher com o OpenCode oficial** e em **várias conversas em paralelo**.

*Comparado com o original v2.60.31 / Desktop 2.2.32, em 27/11/2026.*

| Recurso | Este | Original | Vence |
|---|:-:|:-:|---|
| Troca o IP sozinho no limite e continua no mesmo chat | ✅ | ✅ | empate |
| Testa o IP novo num chat temporário antes de retomar | ✅ | ✅ | empate |
| WARP, Tor, proxies grátis, SOCKS5, VPN Gate | ✅ | ✅ | empate |
| **Várias conversas ao mesmo tempo, cada uma com IP próprio** (pool de túneis) | ✅ | ❌ | **este** |
| **Aprende faixas de IP "queimadas"** e foge delas | ✅ | ❌ (só lembra IPs já usados) | **este** |
| **Troca instantânea** para um túnel reserva já testado | ✅ | ❌ | **este** |
| Painel com gráfico de quanto cada IP durou | ✅ | ❌ | **este** |
| Fila de pedidos rodando em paralelo (`INICIAR.bat fila`) | ✅ | ❌ | **este** |
| Instalador que confere e instala Python, WARP, Node e Desktop | ✅ | ❌ | **este** |
| Em português, com DeepSeek V4.1 max e mensagem de retomada já configurados | ✅ | parcial (tem tradução) | **este** |
| Orquestrador de agentes e bridge para o Claude Code | ✅ | ❌ | **este** |
| Usa o **OpenCode Desktop oficial** (atualiza pela própria OpenCode) | ✅ | ❌ (app modificado, instalador sem assinatura) | **este** |
| Só scripts que dá para ler; nada se atualiza sozinho por baixo dos panos | ✅ | ❌ (tem atualizador próprio) | **este** |
| Testes automáticos a cada push | ✅ | ❌ | **este** |
| App com botões (Auto, Reset limit, Status, Stop) em vez de menu de terminal | ❌ | ✅ | **original** |
| Funciona **sem o app Cloudflare WARP** instalado (WARP embutido) | ❌ | ✅ | **original** |
| Linux e macOS | ❌ (só Windows) | ✅ | **original** |
| Retomada invisível (sem mensagem no chat) | ✅ (Desktop e terminal) | ✅ | empate |
| Mullvad, Windscribe e Route64 | ❌ | ✅ (no app) | **original** |
| Provedores DeepAI e OmniRoute prontos | ❌ | ✅ | **original** |
| Releases com `SHA256SUMS` para conferir o download | ✅ | ✅ | empate |

**Use este se:** você está no Windows, quer **mais de uma conversa ao mesmo tempo**, quer que a troca de IP **não caia de novo numa faixa ruim**, e prefere o OpenCode oficial com scripts que dá para ler.

**Use o original se:** você está no Linux ou no Mac, quer um app com botões, ou não quer instalar o app do Cloudflare WARP.

---

## 📦 O que precisa ter

Só Windows 10 ou 11. O `INICIAR.bat instalar` confere tudo e oferece instalar o que faltar (pelo **winget**).

| Programa | Para quê | Precisa? |
|---|---|---|
| **Cloudflare WARP** | trocar o IP | ✅ sim — <https://1.1.1.1/> |
| **Python 3** | achar o chat que bateu o limite para continuar nele | ✅ sim — <https://www.python.org/downloads/windows/> *(marque "Add python.exe to PATH")* |
| **OpenCode Desktop** | o app onde você conversa | ✅ sim — <https://opencode.ai/download> |
| **Node.js LTS** | bridge do Claude Code (opcional) | recomendado — <https://nodejs.org/en/download> |
| **Git** | clonar e atualizar | só se for clonar (dá para baixar o ZIP) — <https://git-scm.com/download/win> |

O comando `opencode` (a versão de terminal) não precisa ser instalado à mão: se faltar, o launcher baixa sozinho.

---

## ⚡ Instalar

**1. Baixe o projeto** (um dos dois):

- **Versão estável (recomendado):** em [Releases](https://github.com/pomoudoro/openinfinite-code/releases/latest), baixe o `openinfinite-code-vX.Y.Z.zip` e extraia (por exemplo em `Documentos\openinfinite-code`). Para conferir que o arquivo veio inteiro e sem alteração:

  ```powershell
  Get-FileHash .\openinfinite-code-v2.65.0.zip -Algorithm SHA256
  ```

  O resultado tem que ser igual à linha do ZIP no `SHA256SUMS` do mesmo release.
- **Com Git** (versão em desenvolvimento, atualiza com `git pull`):

  ```powershell
  git clone https://github.com/pomoudoro/openinfinite-code.git
  ```

**2. Instale.** Na primeira vez, dois cliques em `INICIAR.bat` já chamam o instalador. Para rodar o instalador de novo (atualizar, ligar o pool etc.), use `INICIAR.bat instalar`. Ele:
- confere Python, WARP, OpenCode Desktop e Node.js, e oferece instalar o que faltar;
- copia o launcher para `%LOCALAPPDATA%\opencode-infinite\`;
- grava os padrões: português, modelo `deepseek-v4.1-flash-free#max`, troca de IP automática e a mensagem de retomada;
- **pergunta se você quer o pool de túneis** (Enter = sim) e já deixa tudo ligado;
- termina com **"Pronto"** ou com a lista do que ainda falta, com os links.

Instale o que faltar e rode `INICIAR.bat instalar` de novo até aparecer "Pronto". Ele pode rodar quantas vezes você quiser: nada é apagado e tudo que ele troca ganha um backup antes.

> [!IMPORTANT]
> **Primeira vez com o WARP:** abra o app **Cloudflare WARP** uma vez e aceite os termos. Sem isso, o launcher avisa *"WARP is not usable"*.

---

## ▶️ Primeiro uso

**Com o pool (recomendado):** abra `INICIAR.bat --pool` (atalho ou terminal) ou dê dois cliques em `INICIAR.bat` e siga **2 → 5 → 1**.
- Na primeira vez ele prepara os túneis, o que pode levar ~2 minutos (mostra o progresso; não feche essa janela até terminar). Das próximas vezes é rápido.
- Abre o OpenCode Desktop já num túnel próprio.
- **Quer outra conversa ao mesmo tempo?** Rode `INICIAR.bat --pool` de novo. A segunda janela em diante abre o OpenCode no terminal (o Desktop só abre uma vez por PC), cada uma com o seu IP.
- **Usar vários túneis de uma vez:** `INICIAR.bat --pool 4` (ou `INICIAR.bat --pool 4 "C:\pasta\do\projeto"`) abre 4 janelas em ondas de 4, cada uma no seu túnel. Vale de 1 a 32, limitado por `WPOOL_MAX` (padrão 8) e pelas cotas vivas (`/64` distintas); acima de 4 o pool cria túneis novos até `WPOOL_MAX` e avisa se o pedido for cortado.

**Sem o pool:** dois cliques em **`INICIAR.bat`** e siga **2 → 1 → 1**:

| Tela | Escolha |
|---|---|
| Início | **[2] Iniciar o OpenCode** |
| Conexão | **[1] WARP** |
| Menu | **[1] Nova IP e iniciar o OpenCode** |

> [!TIP]
> Use o **[2]** da tela inicial, não o [1] *opencode automático*: o [1] pula as escolhas e abre uma sessão nova, enquanto o [2] passa pela conexão e pega um IP novo antes de abrir o Desktop, que é o caminho testado com a retomada automática.

Depois é só conversar. **Quando o limite chegar, você não precisa fazer nada:** o launcher troca o IP, confere que mudou e o mesmo chat continua, sem nenhuma mensagem aparecer na conversa (no Desktop e no terminal). Para ver uma mensagem no chat em vez disso, desligue **5. Definições → Sessão → Retomada invisível**.

---

## 🗓️ Dia a dia

| Quero... | Faço |
|---|---|
| Abrir | `INICIAR.bat --pool` (pool) ou `INICIAR.bat` → **2 - 1 - 1** (WARP) |
| Abrir num projeto específico | arraste a pasta do projeto em cima do `INICIAR.bat`, ou use `INICIAR.bat --pool "C:\pasta"` |
| Outra conversa em paralelo | rode `INICIAR.bat --pool` de novo |
| Várias conversas de uma vez | `INICIAR.bat --pool 4` (1 a 32 janelas; limitado por `WPOOL_MAX` e pelas cotas vivas) |
| Ver os túneis e os IPs | `INICIAR.bat pool` → **1** |
| Acompanhar o pool numa página | `INICIAR.bat pool` → **9**: gráfico de quanto cada IP durou, túneis, faixas boas e queimadas, últimas trocas. Recarrega sozinha |
| Ver faixas de IP boas e queimadas | `INICIAR.bat pool` → **8** |
| Arrumar a pasta de estado | `INICIAR.bat pool` → **L** (arquiva cópias antigas; não apaga nada) |
| Rodar pedidos sozinhos em paralelo | `INICIAR.bat fila "pedido"` e depois `INICIAR.bat fila dispatcher` dentro da pasta do projeto |
| Trocar o IP na mão | no `INICIAR.bat`: *Iniciar o OpenCode* → *Trocar IP (teste)* |
| Mudar modelo, mensagem de retomada etc. | `INICIAR.bat` → **5. Definições** |

**Ligar ou desligar o pool depois:** rode `INICIAR.bat instalar` de novo (ele pergunta), ou em `INICIAR.bat` → **5. Definições**:

| Grupo | Opção | Pool ligado |
|---|---|---|
| Ligação | Método de ligação | **WIREGUARD** |
| Pool de túneis | Usar o pool de túneis | **Ativado** |
| Pool de túneis | Túneis no pool | **4** (até 32; *Most tunnels* começa em 8) |
| Inicialização | Várias janelas | **Ativado** |

O *Método de ligação = WIREGUARD* só importa para o menu e para `--auto`: o pool em si não usa o app WireGuard nem arquivos `.conf`, e `INICIAR.bat --pool` já força `EGRESS=WIREGUARD`. Cada janela extra usa cerca de 0,6 GB de RAM; cada túnel, uns 30 MB.

---

## 🔄 Atualizar

```powershell
cd openinfinite-code
git pull
```

Depois é só abrir o `INICIAR.bat` (ou `INICIAR.bat --pool`): ele percebe que os arquivos mudaram e atualiza a cópia instalada sozinho (inclusive as traduções). Quem usa o ZIP baixa o release novo, extrai por cima e roda `INICIAR.bat instalar`.

---

## 🧯 Problemas comuns

| Sintoma | Solução |
|---|---|
| *"O Windows protegeu o computador"* ao abrir um `.bat` do ZIP | **Mais informações → Executar assim mesmo**. Acontece com qualquer `.bat` baixado da internet; o instalador libera os outros arquivos da pasta. |
| O `INICIAR.bat` instalou o Python/Node mas ainda diz que falta | Feche a janela e rode `INICIAR.bat instalar` de novo: o Windows só atualiza o PATH em janelas novas. |
| *"WARP is not usable - OpenCode was not started"* | Abra o app do Cloudflare WARP uma vez e aceite os termos. Se continuar, no terminal: `warp-cli registration new` e `warp-cli connect`. |
| O `INICIAR.bat --pool` diz que o pool está desligado | Rode `INICIAR.bat instalar` e responda sim ao pool, ou ligue nas Definições (tabela acima). |
| No 2-5-1 o launcher pede arquivos `.conf` ou pergunta "continuar direto?" | O pool não subiu (ou está desligado): o WIREGUARD sem pool procura arquivos `.conf` seus. Responda **N** e verifique com `INICIAR.bat pool status`; para abrir direto use `INICIAR.bat --pool`, que força o pool e não pede `.conf`. |
| O launcher reclama que não achou arquivos `.conf` (*"no .conf files"*) | O pool não subiu. Não responda **S** para "continuar direto?" (sairia pelo IP da casa): veja `INICIAR.bat pool status`, ligue o pool nas Definições e confira `pool\boot-slotNN.log`. |
| `INICIAR.bat pool status` mostra `quota slots: 0/N` | Nenhum túnel passou no teste: o pool baixa `wgcf`/`wireproxy` do GitHub na primeira vez (veja `pool\boot-slotNN.log`), antivírus/firewall pode bloquear os executáveis, e a rede precisa deixar sair UDP 2408. Detalhes: `INICIAR.bat pool diagnose` e `%LOCALAPPDATA%\opencode-infinite\recovery-events.jsonl`. |
| O `INICIAR.bat --pool` abriu menos janelas que o pedido | Ele corta nas cotas vivas (`/64` distintas) e em `WPOOL_MAX` do config (padrão 8), e avisa no console. Aumente *Most tunnels* (até 32) e *Tunnels in the pool*, ou use `INICIAR.bat pool up N`. |
| Fechei a janela do primeiro boot do pool e os túneis sumiram | Não feche a janela durante a preparação inicial (~2 min). Se fechar, rode `INICIAR.bat --pool` ou `INICIAR.bat pool up` de novo. |
| Um `.bat` antigo (`POOL.bat`, `INICIAR-POOL.bat`, `FILA.bat`, `INSTALAR.bat`) não existe mais | Foram unificados em `INICIAR.bat`: use `INICIAR.bat --pool`, `instalar`, `pool ...` e `fila ...`. Atualize a pasta (`git pull` ou ZIP novo) e rode `INICIAR.bat instalar`. |
| A janela do pool abriu no WARP | Todos os túneis estavam ocupados e o pool já estava no máximo. Feche uma janela ou aumente *Máximo de túneis*. |
| A retomada não acha o chat | Confira `python --version` no terminal. Se abrir a Microsoft Store, instale o Python pelo link acima marcando *Add to PATH*. |
| Desktop app aparece como *not installed* | Instale pelo <https://opencode.ai/download> e, no menu de modo, use *Detect the desktop app again*. |
| Bateu o limite e o launcher **perguntou** em vez de trocar o IP | O seu `patterns.conf` é antigo. Rode `INICIAR.bat instalar`: ele guarda um backup e volta aos padrões. |
| *ECONNRESET* e "Attempt 2 - retrying" | Um túnel travou e o vigia o reabriu; o OpenCode tenta de novo sozinho em segundos. |
| Funciona com o OpenCode em português? | Sim. O launcher procura o código do erro no log e no banco do OpenCode, que fica em inglês em qualquer idioma da interface. |
| Quero ver o que aconteceu | `%LOCALAPPDATA%\opencode-infinite\launcher.log` (o pool grava em `recovery-events.jsonl`). |
| Aparece pedido de atualização do launcher, ou rodei um `.bat` do projeto original | Rode `INICIAR.bat instalar` desta pasta de novo para voltar a esta versão. |

---

## 🎁 Extras que vêm junto

| | Recurso | Detalhe |
|---|---|---|
| 🧠 | **DeepSeek V4.1 Flash Free (max)** | modelo padrão do OpenCode e da retomada. Para trocar: **5. Definições → Sessão**. |
| 🎯 | **Orquestrador** | agentes `orchestrator`, `builder`, `tester`, `reviewer`, `researcher`, `reverser`, `ask` e `debug`. No OpenCode, troque com **Tab**. Veja [orchestrator/](orchestrator/README.md). |
| 🤝 | **Bridge Claude Code** *(opcional)* | o Claude Code delega tarefas ao DeepSeek pelo OpenCode Infinite. Veja [claude-bridge/](claude-bridge/README.md). |
| 🚫 | **Sem update de terceiros** | a autoatualização do launcher original foi removida: nada troca esta versão por baixo dos panos. |

---

## 🛠️ Para quem quer mexer no projeto

- **Como o pool funciona por dentro**, comandos do `warp-pool.ps1` e testes manuais: [docs/pool.md](docs/pool.md)
- **O que mudou em cada versão:** [CHANGELOG.md](CHANGELOG.md)
- **Publicar uma versão:** atualize `VERSION` e o `CHANGELOG.md` (seção `## vX.Y.Z`), depois `git tag vX.Y.Z` e `git push origin vX.Y.Z`. O GitHub Actions roda os testes, monta o ZIP, gera o `SHA256SUMS` e publica o release.
- **Testes automáticos** (sem túnel, sem rede): `powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1`. O GitHub Actions roda os mesmos testes a cada push.
- **Onde ficam os dados:** `%LOCALAPPDATA%\opencode-infinite\` (`config.json`, `launcher.log`, `pool\`, `backup\`).

```text
openinfinite-code/
├── INICIAR.bat             entrada única: launcher, --pool, instalar, pool, fila
├── launcher/               o launcher, o pool (warp-pool.ps1), a retomada, idiomas e temas
├── orchestrator/           agentes do orquestrador
├── claude-bridge/          MCP Claude Code → OpenCode (opcional)
├── scripts/instalar.ps1    lógica do instalador (INICIAR.bat instalar)
├── docs/                   documentação técnica
└── tests/                  testes automáticos
```

---

## 📜 Créditos e licença

Baseado no [OpenCode Infinite](https://gitlab.com/jekooo/opencode-infinite) (GPL-3.0), com retomada pelo Desktop, pool de túneis, padrões em português, DeepSeek V4.1 max, orquestrador, bridge para o Claude Code e sem a autoatualização do projeto original.
Distribuído sob a mesma licença: [GPL-3.0](LICENSE). Não é um projeto oficial do OpenCode nem da Cloudflare.
