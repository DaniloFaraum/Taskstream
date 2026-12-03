# Protocolo de teste de usabilidade com usuários — TaskStream

> **Situação:** protocolo pronto; as sessões com participantes reais **ainda não foram aplicadas**.
> Este arquivo foi reconstruído em 03/12/2026 a partir da seção 5.3.2 da documentação final (`docs/TaskStream_Documentacao_Final.pdf`), porque a versão original não foi localizada. As tarefas usam os rótulos reais do app (os mesmos de `mobile/test/usability_test.dart`).

| Item | Definição |
|---|---|
| Produto | TaskStream (versão 1.0, Item 6) — app Flutter na Web/Windows e em largura de celular (360 px), API em `http://localhost:8086` |
| Objetivo | Verificar se usuários dos perfis das personas completam as tarefas principais sem ajuda, com poucos toques e poucos erros, e medir a satisfação (SUS) |
| Participantes | 5: 3 no perfil da persona **Lucas Mendes** (freelancer / agência, com cliente) e 2 no perfil da persona **Camila Rocha** (tech lead / dev) |
| Tarefas | 7 (seção 4) |
| Métricas | Sucesso, tempo, número de toques, erros e SUS (meta **≥ 68**) |
| Duração | ~30 min por sessão |
| Equipe | 1 moderador e 1 observador (anota tempo, toques e erros) |

## 1. Recrutamento

| Perfil | Qtd. | Critérios |
|---|---|---|
| Lucas Mendes | 3 | Trabalha como freelancer ou em agência pequena; acompanha projetos com clientes; já usou ou recebeu um quadro de tarefas (Trello, planilha, lista) |
| Camila Rocha | 2 | Desenvolvedor(a) ou líder técnico(a) de time pequeno; usa GitHub e terminal no dia a dia |

Ninguém do grupo nem quem já viu o app participa. Cinco participantes bastam para encontrar a maior parte dos problemas de usabilidade (NIELSEN, 2000).

## 2. Preparação do ambiente

1. Na pasta do Item 6: `docker compose up -d db` e `cd backend && go run .` (API em `:8086`).
2. `cd mobile && flutter run -d edge`. Para o celular, usar a janela em 360 px ou um aparelho na mesma rede.
3. Criar um quadro de demonstração com cards nas quatro colunas (Backlog, To do, In Progress, Done) e deixá-lo em "Seus quadros" (recentes).
4. Para a T5, ter o token de administração do quadro guardado no aparelho.
5. Para a T7, ter o arquivo `backend/internal/integrations/testdata/trello_export.json` na área de trabalho.
6. Limpar os quadros recentes entre participantes (exceto o de demonstração).
7. Gravar a tela somente com autorização no termo (seção 7).

## 3. Roteiro da sessão

1. **Boas-vindas (2 min):** explicar que o teste avalia o aplicativo, não a pessoa, e pedir para pensar em voz alta.
2. **Termo de consentimento (2 min):** ler e assinar (seção 7).
3. **Perguntas iniciais (3 min):** profissão, ferramentas de tarefas que usa, se já precisou mostrar andamento a um cliente.
4. **Tarefas (15 min):** ler cada tarefa em voz alta, uma por vez, sem indicar onde clicar. O moderador só ajuda se a pessoa pedir ou ficar parada por 60 s; nesse caso a tarefa conta como falha.
5. **SUS (3 min):** questionário da seção 6.
6. **Conversa final (5 min):** o que foi mais fácil, o que confundiu, se usaria com clientes.

## 4. Tarefas

A meta de toques vem do RNF01 e da medição automatizada (Tabela 7 da documentação). Digitação não conta como toque.

| # | Cenário lido ao participante | Critério de sucesso | Meta |
|---|---|---|---|
| T1 | "Você começou um projeto novo para a Loja da Ana. Crie um quadro para ele e guarde o acesso para não perder." | Quadro criado; link e token copiados ("Copiar os dois"); board aberto | 3 toques + digitar o nome; ≤ 60 s |
| T2 | "Abra de novo o quadro que você usou por último." | Board aberto a partir de "Seus quadros" | 1 toque; ≤ 15 s |
| T3 | "Adicione a tarefa 'Enviar orçamento' ao quadro." | Card criado com o título | 2 toques + digitar o título; ≤ 30 s |
| T4 | "No celular, a tarefa 'Definir paleta de cores' foi concluída. Atualize o quadro." | Card em Done (pelo campo Progress ou arrastando) | 4 toques; ≤ 45 s |
| T5 | "Seu cliente quer acompanhar o projeto, mas não pode mexer em nada. Gere um link para ele." | Link somente leitura gerado e copiado | 3 toques + digitar o rótulo; ≤ 60 s |
| T6 | "Você vai mostrar o quadro numa reunião. Deixe-o em tela cheia e depois volte ao normal." | Modo Apresentação ativado e encerrado | ≤ 30 s |
| T7 | Perfil Lucas: "Traga para o TaskStream o quadro exportado do Trello que está na área de trabalho." Perfil Camila: "Gere um token para usar o quadro pelo terminal." | Importação concluída **ou** token da CLI gerado e copiado | ≤ 90 s |

## 5. Métricas e registro

- **Sucesso:** 1 = concluiu sem ajuda; 0,5 = concluiu com uma dica; 0 = não concluiu.
- **Tempo:** do fim da leitura do cenário até o critério de sucesso.
- **Toques:** contados pelo observador (ou pela gravação).
- **Erros:** caminho errado que precisou ser desfeito, ação na tela errada, mensagem de erro.
- **Problemas observados:** cada um recebe severidade de 0 a 4, a mesma escala da avaliação heurística (seção 5.3.2):

| Severidade | Significado | Tratamento |
|---|---|---|
| 0 | Não é problema de usabilidade | — |
| 1 | Cosmético | Corrigir se sobrar tempo |
| 2 | Menor | Baixa prioridade |
| 3 | Maior | Crítico: corrigir antes da próxima versão |
| 4 | Catástrofe | Crítico: corrigir imediatamente |

### Planilha de registro (uma linha por participante e tarefa)

| Participante | Perfil | Tarefa | Sucesso (0 / 0,5 / 1) | Tempo (s) | Toques | Erros | Observações / problema (severidade) |
|---|---|---|---|---|---|---|---|
| P1 | Lucas | T1 | | | | | |
| P1 | Lucas | T2 | | | | | |
| … | | | | | | | |
| P5 | Camila | T7 | | | | | |

### Resumo esperado após as sessões

| Tarefa | Taxa de sucesso | Tempo médio | Toques médios | Erros totais |
|---|---|---|---|---|
| T1 … T7 | | | | |
| **SUS médio** | meta ≥ 68 | | | |

## 6. Questionário SUS (System Usability Scale)

Resposta de 1 (discordo totalmente) a 5 (concordo totalmente):

1. Eu acho que gostaria de usar este sistema com frequência.
2. Eu achei o sistema desnecessariamente complexo.
3. Eu achei o sistema fácil de usar.
4. Eu acho que precisaria do apoio de um técnico para conseguir usar este sistema.
5. Eu achei que as diversas funções deste sistema estavam bem integradas.
6. Eu achei que havia muita inconsistência neste sistema.
7. Eu imagino que a maioria das pessoas aprenderia a usar este sistema rapidamente.
8. Eu achei o sistema muito complicado de usar.
9. Eu me senti muito confiante usando o sistema.
10. Eu precisei aprender muitas coisas antes de conseguir usar este sistema.

**Cálculo (BROOKE, 1996):** nos itens ímpares, nota − 1; nos pares, 5 − nota; some os 10 valores e multiplique por 2,5 (resultado de 0 a 100). A meta do projeto é média **≥ 68**.

## 7. Termo de consentimento livre e esclarecido

> Eu, ______________________________________, aceito participar voluntariamente do teste de usabilidade do aplicativo TaskStream, projeto acadêmico do curso de Desenvolvimento de Software Multiplataforma da Fatec Osasco (disciplina LDDM, 2026/2).
>
> Fui informado(a) de que: (1) o objetivo é avaliar o aplicativo, e não a mim; (2) a sessão dura cerca de 30 minutos e posso desistir a qualquer momento, sem prejuízo; (3) serão anotados tempo, toques, erros e comentários, e minhas respostas ao questionário; (4) os dados serão usados apenas para fins acadêmicos, de forma anônima (identificados como P1 a P5), conforme a Lei nº 13.709/2018 (LGPD); (5) nenhum dado pessoal sensível será coletado e os quadros usados no teste contêm apenas dados fictícios.
>
> ☐ Autorizo a gravação da tela (sem áudio nem imagem do rosto), apenas para conferência das métricas.
> ☐ Não autorizo a gravação.
>
> Local e data: ____________________  Assinatura: ______________________________

## 8. Depois das sessões

1. Preencher a planilha e calcular o SUS de cada participante e a média.
2. Agrupar os problemas iguais e atribuir severidade.
3. Corrigir os problemas de severidade 3 e 4 e criar um teste automatizado para cada um, como foi feito na avaliação heurística (H1–H8).
4. Registrar os resultados no portfólio extensionista (itens 6, 14 e 17) e na documentação.

## Referências

- BROOKE, J. SUS: a "quick and dirty" usability scale. In: JORDAN, P. W. et al. (ed.). *Usability evaluation in industry*. London: Taylor & Francis, 1996. p. 189-194.
- NIELSEN, J. *Why you only need to test with 5 users*. Nielsen Norman Group, 2000.
- NIELSEN, J. *10 usability heuristics for user interface design*. Nielsen Norman Group, 1994.
