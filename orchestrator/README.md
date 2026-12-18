# Orquestrador: modos e agentes

O `INICIAR.bat instalar` copia os agentes desta pasta para `%USERPROFILE%\.config\opencode\agents\`, assim eles ficam disponíveis em **qualquer projeto**. No OpenCode, aperte **Tab** para trocar de agente e escolha `orchestrator`.

> Prefere por projeto? Copie `agents\` para `.opencode\agents\` dentro do projeto.

## Regra de bolso

| Modo | Em uma frase | Edita arquivo? |
|---|---|---|
| `orchestrator` | Decompõe, delega a subagentes, acompanha e sintetiza. | Não |
| `build` *(nativo)* | Implementa direto: edita, compila, roda o comando. | Sim |
| `plan` *(nativo)* | Analisa, mapeia, planeja e revisa sem alterar. | Não |
| `ask` | Responde pergunta sobre o código com citação `arquivo:linha`. | Não |
| `debug` | Reproduz a falha, prova a causa raiz e corrige com diff mínimo. | Sim |

## Subagentes que o orquestrador usa

| Precisa de | Subagente |
|---|---|
| Localizar arquivos, símbolos, fluxo ou dependências | `explore` *(nativo)* |
| Implementar, corrigir, refatorar ou compilar | `builder` |
| Rodar build e testes, ler artefatos e comparar com a baseline | `tester` |
| Investigar binário, offsets, protocolo | `reverser` |
| Revisar o diff, procurar regressões | `reviewer` |
| Consultar documentação externa, API ou versão | `researcher` |
| Avaliar arquitetura, tradeoffs e desenho antes de codar | `architect` |
| Medir gargalos de performance e propor otimização | `optimizer` |
| Tarefa multi-etapa fora das categorias acima | `general` *(nativo)* |

## Modelos e contenção

| Papel | Agentes | Modelo |
|---|---|---|
| Cérebro (decide, delega, sintetiza) | `orchestrator`, `ask`, `debug` | `opencode/deepseek-v4.1-flash-free#max` |
| Trabalho pesado (rápido) | `builder`, `tester`, `reviewer`, `researcher`, `reverser`, `architect`, `optimizer`, `explore`, `general` | `opencode/deepseek-v4.1-flash-free#max` |

- Cada agente tem `steps` próprio (ex.: `builder` 12, `tester` 8, `reviewer` 6, `reverser` 10, `architect`/`optimizer` 8) para não divagar em laço.
- Subagentes negam as ferramentas MCP pesadas (`rea_*`, `openmotion_*`, `windows-mcp_*`, `browse_*`); `researcher` mantém `browse`, `reverser` mantém `rea` e `debug` mantém `browse` e `windows-mcp`. Os modos nativos `build` e `plan` mantêm todas.
- A config global aponta `default_agent` para `orchestrator`. Trocar o modelo de um agente é editar uma linha `model:` no frontmatter dele.

## Pipeline padrão

```text
explore (se precisar) → builder → tester → reviewer → builder corrige → tester repete
```

Termina em **(a) fechado**: testes verdes e revisão sem achado bloqueante; ou **(b) pendência explícita**: o que falta, por quê, e qual artefato comprova o estado atual.

## Contrato de prompt (todo pedido a um subagente leva os 5 campos)

| Campo | Conteúdo |
|---|---|
| Objetivo | Uma frase verificável ("fazer Y passar em Z", não "melhorar X"). |
| Caminhos relevantes | Arquivos e pastas que o subagente lê antes de agir. |
| Restrições | O que não pode mudar: arquivos, estilo, encoding, escopo. |
| Critério de aceite | Comando, saída, arquivo ou contagem que comprova. |
| Formato do relatório | Status, arquivos alterados, comandos, saída, pendências, próximo passo. |

## Quando trocar de modo

- Cabe em 1 ou 2 arquivos, causa conhecida e aceite óbvio: **`build`**.
- Apareceu um 3º arquivo, atravessa módulos ou precisa de revisão independente: **`orchestrator`**.
- Falha reproduzível com causa desconhecida: **`debug`**.
- Só entender ou planejar, sem gravar: **`plan`** ou **`ask`**.
- Pergunta conversacional ("como funciona X?"): responda direto; não monte pipeline.

## Regras que valem em todos os modos

- Não inventar resultado: sem comando e saída, não está provado.
- Teste que falha não se conserta editando o teste.
- Preservar encoding, BOM e quebra de linha; seguir o estilo do arquivo vizinho.
- Sem refatoração de carona.
- Se o repositório tiver `AGENTS.md`, os comandos e convenções dele valem como baseline de aceite.
- Não montar pipeline para pergunta conceitual ou resposta curta: sai direto.
