# Item 6 — Testes funcionais e de usabilidade, correções, documentação final e pitch

Entrega de 28/11/2026. Este item é o **projeto completo e final**: tem tudo dos Itens 2 a 5 (núcleo do Kanban, tempo
real, links somente leitura, Modo Apresentação, importação do Trello, CLI e GitHub) **mais** as correções encontradas
nos testes deste item, a documentação final e a apresentação.

Stack: Flutter/Dart (app) · Go 1.23 + Gin (API) · PostgreSQL 16 em container.
Banco e portas próprios (Compose `taskstream6`, banco em `localhost:55436`, API em `:8086`): roda ao mesmo tempo que
os outros itens.

## Como rodar

```
docker compose up -d db                     # PostgreSQL 16 (aplica db/schema.sql na 1ª vez)
cd backend && go run .                      # API em http://localhost:8086
cd mobile && flutter pub get && flutter run -d edge     # app (API_URL padrão: http://localhost:8086)
```

## Testes (um comando)

```
powershell -ExecutionPolicy Bypass -File scripts\executar_testes.ps1
```

Sobe o banco, roda `go vet` + `go test -race`, `flutter analyze` + `flutter test` e, se a API estiver no ar, o e2e;
grava o relatório em `docs/testes/resultado_execucao.txt`.

### O documento final de entrega esta em docs/TaskStream_Documentacao_Final.pdf
