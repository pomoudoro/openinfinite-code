# AGENTS.md — openinfinite-code

Guia para agentes de IA que trabalham neste repositório. Leia antes de editar.

## O que é

OpenInfinite Code: launcher Windows (BAT + PowerShell 5.1) para OpenCode Desktop/CLI com troca automática de IP no limite grátis (Cloudflare WARP e pool de túneis WireGuard), retomada invisível da conversa e instalador. Licença GPL-3.0. Interface, mensagens e docs em português (PT-BR).

## Mapa

| Caminho | Conteúdo |
|---|---|
| `INICIAR.bat` | Entrada única: duplo clique abre o launcher; `instalar`, `pool ...`, `fila ...`, `--pool [N] [pasta]` |
| `scripts\instalar.ps1` | Instalador (chamado por `INICIAR.bat instalar`): checa dependências, copia o launcher, grava padrões e instala os agentes do orquestrador |
| `launcher\` | Launcher (`OpenCode Infinite.bat`), `warp-pool.ps1`, `multi-dispatcher.ps1`, retomada, idiomas, temas |
| `orchestrator\agents\` | Agentes globais do OpenCode copiados pelo instalador para `%USERPROFILE%\.config\opencode\agents\` |
| `claude-bridge\` | Bridge MCP opcional Claude Code → OpenCode |
| `docs\` | Documentação técnica (ex.: `docs\pool.md`) |
| `tests\run-tests.ps1` | Suíte automática; roda sem túnel e sem rede |

## Comandos

- Testes (obrigatório antes de declarar pronto):
  `powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1`
- Não há build: o projeto é scripts. A suíte faz parse de todo `.ps1` e dos blocos PowerShell embutidos no launcher.
- Dados de execução ficam em `%LOCALAPPDATA%\opencode-infinite\` (`config.json`, `launcher.log`, `pool\`, `backup\`). Não edite esse estado em testes nem à mão.

## Convenções

- **Encoding:** UTF-8 sem BOM. No PowerShell 5.1, `Get-Content` sem `-Encoding UTF8` lê como ANSI e corrompe acentos; use `[IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)` ou `-Encoding UTF8`.
- **Line endings:** `.bat`/`.cmd` e `.ps1` em CRLF; `.sh` em LF. Preserve os do arquivo vizinho.
- **PowerShell 5.1:** não existe `&&`/`||`; use `;` ou `if`. Evite sintaxe só de PS 7 (`??`, `?:`, `-Parallel`).
- **`.bat`:** o cmd lê batch com CRLF; não salve `.bat` em LF. Evite acentos em rótulos/eco sem `chcp` adequado.
- **Testes:** falha de teste não se conserta editando o teste para passar; conserte a causa ou documente a divergência. Teste novo entra em `tests\run-tests.ps1` no mesmo estilo (`Check 'nome' ($cond) 'detalhe'`).
- **Escopo:** diff mínimo, sem refatoração de carona. Preserve o que já está funcionando.
- **WIP local:** se `git status` mostrar `launcher/warp-pool.ps1` modificado e o pedido não for sobre ele, não toque nem reverta essas mudanças.

## Agentes do orquestrador (`orchestrator\agents\`)

- Fonte de verdade é esta pasta; o `INICIAR.bat instalar` copia os `.md` por cima de `~/.config/opencode/agents/`. Editar só a cópia global se perde no próximo install.
- Frontmatter na V2 do OpenCode: `description`, `mode`, `model`, `color`, `steps`, `permissions` (lista `action`/`resource`/`effect`). Não use campos legados (`prompt`, `permission`, `tools`, `temperature`, `maxSteps`, `disable`).
- Modelos: primários (`orchestrator`, `ask`, `debug`) e subagentes (`builder`, `tester`, `reviewer`, `researcher`, `reverser`, `architect`, `optimizer`) usam `opencode/deepseek-v4.1-flash-free#max`; `muse-ember-1.1-free` não é mais usado porque o provedor só aceita `tool_choice` automático (subagentes falham com "only auto is supported for tool_choice").
- O orquestrador só delega para os subagentes listados na matriz e nas permissões `subagent`; ao criar ou renomear um agente, atualize `orchestrator.md`, `orchestrator\README.md` e o teste de frontmatter em `tests\run-tests.ps1`.
- Subagentes negam ferramentas MCP pesadas por padrão; `researcher` mantém `browse`, `reverser` mantém `rea`, `debug` mantém `browse` e `windows-mcp`, e os modos primários nativos (`build`, `plan`) mantêm todas.

## Release

1. Atualize `VERSION` e o topo do `CHANGELOG.md` com a seção `## vX.Y.Z`.
2. Commit e `git tag vX.Y.Z`; `git push origin vX.Y.Z`.
3. O GitHub Actions roda os testes, monta o ZIP, gera `SHA256SUMS` e publica o release.
