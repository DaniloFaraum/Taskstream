# Plano e relatório de testes — TaskStream (Item 6)

> **Origem deste arquivo:** reconstruído em 03/12/2026 porque a versão original não foi localizada. Fontes: a seção 5.3 da documentação final (`docs/TaskStream_Documentacao_Final.pdf`, Tabelas 4 a 8), o código dos testes em `backend/internal/**/*_test.go` e `mobile/test/*.dart`, e uma nova execução completa da suíte em 03/12/2026 (`docs/testes/resultado_execucao.txt`).
> Os IDs CT03 a CT12 e H1 a H8 são os da documentação final. CT01, CT02 e CT06 não aparecem lá e foram numerados nesta reconstrução.

## 1. Objetivo e estratégia

Verificar se o TaskStream atende aos requisitos da seção 4.3 da documentação, nos fluxos das personas Lucas Mendes e Camila Rocha. O app foi testado em camadas:

| Camada | O que cobre | Como roda |
|---|---|---|
| API (integração) | Rotas REST, transações, restrições do banco, concorrência, WebSocket, links, importação e webhook | `go test -race` contra **PostgreSQL 16 real** em container (porta 55436) |
| Unidade do backend | Parser do Trello, cliente da API do Trello (retentativa em 429), assinatura do GitHub, cifra das credenciais | `go test` |
| App (unidade e widget) | Repositório HTTP, controller, cliente de tempo real e telas, com repositório em memória | `flutter test` |
| Responsividade | Nenhuma tela com overflow em 320, 360 e 412 px e no desktop | `flutter test` |
| Usabilidade automatizada | Número de toques das tarefas principais (RNF01) | `flutter test` (`usability_test.dart`) |
| UX e páginas do site | Avisos de prazo, contadores, busca, atalhos, FAQ e Quem somos, alinhamento em 16:9 | `flutter test` |
| Regressão visual | Capturas (goldens) das telas principais | `flutter test` (`screens_test.dart`) |
| Ponta a ponta | App Flutter contra a API no ar, com dois usuários simultâneos | `flutter test test/e2e_api_test.dart` com `TS_API_URL` |
| Análise estática | Problemas de código | `go vet` e `flutter analyze` |

**Critério de aprovação da versão:** 0 falhas em todas as camadas e nenhum problema de usabilidade de severidade 3 ou 4 em aberto.

## 2. Ambiente

| Item | Versão / valor |
|---|---|
| Sistema | Windows, Docker Desktop 28.3.3 |
| Banco | PostgreSQL 16 (`postgres:16-alpine`, container `taskstream6-db`, porta 55436) |
| Backend | Go 1.23.0 (windows/amd64), Gin, `-race` com CGO (gcc MSYS2) |
| App | Flutter 3.16.9 (stable) |
| API para o e2e | `go run .` em `http://localhost:8086` |
| Execução | `powershell -ExecutionPolicy Bypass -File scripts\executar_testes.ps1` |

## 3. Resumo da execução

| Camada | Testes | Execução original (14/11/2026, doc final) | Reexecução (03/12/2026) |
|---|---|---|---|
| API (integração, PostgreSQL real) | 37 | 37 aprovados | 46 aprovados no total do Go (37 + 9), 0 falhas, 0 pulados |
| Unidade do backend (integrações) | 9 | 9 aprovados | (incluído acima) |
| App: unidade e widget | 58 | 58 aprovados | 109 aprovados no total do Flutter, 0 falhas (+1 marcador pulado, ver nota) |
| Responsividade | 10 | 10 aprovados | (incluído acima) |
| Usabilidade automatizada | 6 | 6 aprovados | (incluído acima) |
| Melhorias de UX | 10 | 10 aprovados | (incluído acima) |
| Páginas do site e 16:9 | 10 | 10 aprovados | (incluído acima) |
| Regressão visual (goldens) | 15 | 15 aprovados | (incluído acima) |
| Ponta a ponta (app + API real) | 2 | 2 aprovados | 2 aprovados |
| Análise estática | — | Sem problemas | `go vet`: sem problemas; `flutter analyze`: No issues found |
| **Total** | **157** | **157 aprovados, 0 falhas** | **157 aprovados, 0 falhas** |

Nota: o `~1` do `flutter test` é o marcador `e2e (pulado: defina TS_API_URL)` de `e2e_api_test.dart`. Ele só existe para avisar que o e2e precisa da API; os 2 testes e2e reais rodam na etapa seguinte, com a API no ar.

## 4. Casos de teste funcionais

| ID | Requisito | Pré-condição | Passos | Resultado esperado | Obtido | Teste automatizado |
|---|---|---|---|---|---|---|
| CT01 | RF01 | API e banco no ar | 1. `POST /boards` com título válido. 2. `GET /session` com o token devolvido. 3. Repetir com título vazio, só espaços ou com mais de 120 caracteres | 201; token e token de administração com 22 caracteres; papel `editor`; colunas Backlog, To do, In Progress e Done. Título inválido: 422 | Aprovado | `TestCreateAndSession`, `TestTitleValidation`, `TestIdempotentCreate`; app: "criar quadro abre o board com as 4 colunas do design" |
| CT02 | RNF03 | Dois quadros criados | 1. Conferir no banco se o token aparece em claro. 2. `GET /session` com token inexistente e sem token. 3. Acessar o quadro B com o token do quadro A | Banco guarda só o hash SHA-256. 401 com `application/problem+json` (RFC 7807) nos três casos | Aprovado | `TestTokensStoredHashed`, `TestInvalidTokenAndWrongBoard` |
| CT03 | RF03, RF13 | Usuários A e B conectados ao mesmo quadro pelo WebSocket | 1. A cria um card. 2. Outro usuário move o card para Done | B recebe `card.created` / `card.moved` com o `seq` seguinte e o toast ("Lucas criou TS-1: Home", "Camila moveu TS-1 para Done"); o autor recebe o evento, mas não o toast da própria ação | Aprovado | `TestWSBroadcastBetweenClients`, `TestWSMoveEventAndToast`; e2e "colaboração em tempo real, replay, Client View e revogação" |
| CT04 | RF03, RNF06 | A e B conectados | 1. A conexão de B cai. 2. A faz alterações. 3. B reconecta informando o último `seq` | B recebe exatamente as alterações perdidas, em ordem, sem lacunas nem duplicatas; se o `seq` informado estiver à frente, o servidor pede resincronização | Aprovado | `TestWSReplayAfterReconnect`, `TestWSResyncWhenLastSeqAhead`, `TestWSHelloZeroReplaysHistory`, `TestWSNoDuplicatesUnderConcurrentWrites`; app: "lacuna de seq dispara recarga e novo hello"; e2e |
| CT05 | RF02 | Card na versão 1 | 1. Usuário A move o card (versão 1 → 2). 2. Usuário B tenta mover o mesmo card ainda com a versão 1 | A recebe 200; B recebe 409 (`version-conflict`) e o app reverte e recarrega o quadro em vez de sobrescrever o colega | Aprovado | `TestMoveAndReorder`; app: "conflito de versão reverte e recarrega o quadro" |
| CT06 | RF02 | Coluna com limite WIP = 1 | 1. Criar um card na coluna. 2. Criar o segundo. 3. Mover um card de outra coluna para ela | 1º: 201. 2º e movimentação: 422; o app mostra mensagem e não altera o quadro | Aprovado | `TestWipLimit`; app: "limite WIP bloqueia novo card", "limite WIP vira mensagem de erro e não altera o quadro" |
| CT07 | RF06, RF07 | Link somente leitura gerado pelo administrador | 1. Abrir a sessão com o link de leitor. 2. Tentar criar card, criar coluna e renomear o quadro. 3. Conectar ao WebSocket e o editor criar um card | Papel `viewer`; 403 nas três escritas; o leitor recebe os eventos ao vivo; a Client View não mostra controles de edição | Aprovado | `TestViewerLinkIsReadOnly`, `TestViewerReceivesRealtime`, `TestLinksNeedAdminAndOnlyViewer`; app: "link somente leitura mostra Client View sem edição" |
| CT08 | RF06 | Leitor com o quadro aberto (HTTP e WebSocket) | 1. Administrador revoga o link. 2. Leitor tenta usar o link e reconectar | WebSocket do leitor encerrado com código 4401; HTTP 401; reconexão recusada; o link principal continua válido; revogar de novo é idempotente (204) | Aprovado | `TestRevokeLinkBlocksHTTPAndDropsWebSocket`; app: "link revogado bloqueia edição e encerra a conexão"; e2e |
| CT09 | RF09 | Export do Trello (`testdata/trello_export.json`) | 1. Importar o arquivo. 2. Importar de novo. 3. Mudar dois cards na origem, excluir um card no TaskStream e importar de novo | 2ª importação: nada novo (6 inalterados). 3ª: 2 atualizados, 0 novos, o card excluído localmente não volta | Aprovado | `TestImportTrelloExport`, `TestReimportIsIdempotentAndUpdates`, `TestImportViaTrelloAPI`, `TestImportProgressOverWebSocket`; e2e "Item 5: importa o Trello…" |
| CT10 | RF12, RF13 | Integração GitHub com regras "PR aberto → In Progress" e "merge → Done" | 1. Enviar webhook com assinatura errada. 2. Enviar PR aberto citando TS-n. 3. Reenviar a mesma entrega. 4. Enviar o merge | Assinatura errada: 401. PR aberto: 202 e o card vai para In Progress com o toast "GitHub PR #7 moveu TS-n para In Progress". Reenvio: `duplicate`, sem reprocessar. Merge: card em Done. O segredo não fica em claro no banco | Aprovado | `TestGitHubWebhookAutomation`, `TestGitHubSignature`, `TestSecretBox` |
| CT11 | RF02 | Coluna com 2 cards | Criar e soltar 60 cards seguidos logo abaixo do 1º card (ponto médio entre os vizinhos, como faz o app) | Ordem final preservada | **Falhava** (na 43ª soltura dois cards ficavam com a mesma posição em `numeric(24,10)`); **aprovado após correção** | `TestRepeatedDropsKeepOrder` |
| CT12 | RNF05 | App em largura de celular | Abrir início, criação, board, diálogos e Client View em 320, 360 e 412 px | Nenhum overflow e todas as ações acessíveis | **Falhava** (barra do board estourava de 31 a 198 px; ver H1); **aprovado após correção** | `responsive_test.dart` (10 testes); golden "depois: board 360" |

### Defeito corrigido em CT11 — colisão de posições

- **Causa:** cada soltura no mesmo ponto divide pela metade a distância entre os vizinhos. Na 43ª soltura, a coluna `numeric(24,10)` arredondou e dois cards ficaram com a mesma posição, e a ordem "pulava" entre recargas e entre usuários.
- **Correção (servidor):** se dois vizinhos ficam a menos de 0,001 de distância, a coluna é renumerada (1024, 2048, …) na mesma transação. Cada card reposicionado gera `card.updated` com `rebalanced: true`, sem alterar a versão, para que ninguém receba um conflito falso.
- **Verificação:** `TestRepeatedDropsKeepOrder` passa com as 60 solturas.

## 5. Avaliação heurística (Nielsen) e correções

Fluxos das personas avaliados no navegador e em 320, 360 e 412 px. Severidade de 0 a 4; 3 e 4 são críticos.

| # | Problema | Sev. | Correção | Teste que impede a volta |
|---|---|---|---|---|
| H1 | Barra do quadro estourava de 31 a 198 px no celular; Compartilhar, Integrações e Apresentação ficavam fora da tela | 4 | Abaixo de 760 px, menu "Mais opções" com todas as ações | `responsive_test.dart`; golden "depois: board 360" |
| H2 | Link e token de administração nunca eram exibidos; quem trocasse de aparelho perdia o quadro | 4 | Diálogo "Quadro criado" com "Copiar os dois" | "criar quadro mostra link e token de administração para guardar" |
| H3 | Excluir task e remover coluna sem confirmação | 3 | Confirmação com o efeito descrito | "excluir task e remover coluna pedem confirmação" |
| H4 | Datas no formato mm/dd/aaaa | 3 | Formato brasileiro dd/mm/aaaa | "datas aparecem no formato brasileiro dd/mm/aaaa" |
| H5 | Falha de rede sem opção de tentar de novo | 2 | Botão "Tentar novamente" | "erro de conexão oferece 'Tentar novamente'" |
| H6 | Botão "Fazer Login" sem função num produto sem cadastro | 2 | Explicação do acesso por link | "configurações explica o acesso sem cadastro (sem botão de login sem saída)" |
| H7 | Títulos longos (comuns em importações) deformavam o card | 2 | Título limitado a 3 linhas (`lib/ui/board_page.dart`, `maxLines: 3`) | Nenhum teste específico foi localizado nesta reconstrução |
| H8 | Rótulos em inglês e português misturados (design) | 1 | Mantido; decisão de design registrada | — |

Depois das correções, uma rodada de melhorias de UX acrescentou: avisos de prazo nos cards, contador de tasks, atalho para criar task em coluna vazia, linha indicando onde o card vai cair, busca com contagem e botão de limpar, atalhos de teclado (N, /, Esc, Ctrl+Enter), layout de celular com busca e "Nova Task" na mesma linha, "Desfazer" ao remover dos recentes e páginas próprias de FAQ e Quem somos. Tudo está coberto por `ux_test.dart` e `site_pages_test.dart`.

## 6. Usabilidade automatizada (RNF01)

`usability_test.dart` percorre cada tarefa pelo caminho mais curto e conta toques e digitações.

| Tarefa | Meta | Medido | Resultado |
|---|---|---|---|
| Abrir um quadro recente | 1 toque | 1 toque | Aprovado |
| Criar card | 2 toques | 2 toques + digitar o título | Aprovado |
| Criar quadro e chegar ao board, guardando o token | — | 3 toques + digitar o nome | Medido |
| Mover card no celular, sem arrastar | — | 4 toques (campo Progress) | Medido |
| Gerar link somente leitura para o cliente | — | 3 toques + digitar o rótulo | Medido |
| Recuperar de erro de conexão | — | 1 toque ("Tentar novamente") | Medido |

## 7. Pendências de teste

- **Teste com usuários reais:** protocolo pronto em `docs/usabilidade/protocolo_teste_usabilidade.md`; as sessões ainda não foram aplicadas.
- **Teste de carga:** não houve; o servidor de tempo real roda em uma única instância.
- **Plataformas:** verificado na Web, no Windows e em larguras de celular; não testado em Android físico nem em iOS.
- **Trello pela API:** validado contra um servidor simulado com o formato documentado, não contra uma conta real.

## 8. Como executar

Na pasta `Item6_Testes_Documentacao_Pitch`:

```
docker compose up -d db                     # PostgreSQL 16 em localhost:55436
cd backend && go run .                      # API em :8086 (necessária para o e2e)
powershell -ExecutionPolicy Bypass -File scripts\executar_testes.ps1
```

O script grava o relatório em `docs/testes/resultado_execucao.txt`.
