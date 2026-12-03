package api

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"taskstream/internal/integrations"
	"taskstream/internal/store"
)

func trelloFixture(t *testing.T) M {
	t.Helper()
	raw, err := os.ReadFile("../integrations/testdata/trello_export.json")
	if err != nil {
		t.Fatal(err)
	}
	var m M
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatal(err)
	}
	return m
}

// importAndWait dispara a importação e espera o job terminar.
func (e *env) importAndWait(id, tok string, body M) M {
	e.t.Helper()
	st, job, _ := e.do("POST", "/boards/"+id+"/imports/trello", body, tok)
	if st != 202 {
		e.t.Fatalf("importar: %d %v", st, job)
	}
	eq(e.t, job["status"].(string), "queued", "job enfileirado")
	e.in.Runner.Wait()
	st, job, _ = e.do("GET", "/boards/"+id+"/imports/"+job["id"].(string), nil, tok)
	eq(e.t, st, 200, "status do job")
	return job
}

func stat(job M, k string) int { return int(job["stats"].(M)[k].(float64)) }

func snapshotOf(e *env, tok string) (cols map[string]string, cards map[string]M, labels map[string]M) {
	_, ses, _ := e.do("GET", "/session", nil, tok)
	snap := ses["snapshot"].(M)
	cols, cards, labels = map[string]string{}, map[string]M{}, map[string]M{}
	for _, c := range snap["columns"].([]any) {
		cols[c.(M)["id"].(string)] = c.(M)["title"].(string)
	}
	for _, c := range snap["cards"].([]any) {
		cards[c.(M)["title"].(string)] = c.(M)
	}
	for _, l := range snap["labels"].([]any) {
		labels[l.(M)["id"].(string)] = l.(M)
	}
	return
}

func TestImportTrelloExport(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Importado")
	job := e.importAndWait(id, tok, M{"source": "export", "export": trelloFixture(t)})
	eq(t, job["status"].(string), "completed", "status")
	eq(t, stat(job, "total"), 8, "lidos")
	eq(t, stat(job, "cards"), 6, "criados")
	eq(t, stat(job, "skipped"), 2, "arquivados ignorados")
	eq(t, stat(job, "columns"), 2, "colunas novas (Done reaproveitada)")
	eq(t, stat(job, "labels"), 4, "etiquetas")
	eq(t, stat(job, "attachments"), 2, "anexos")

	cols, cards, labels := snapshotOf(e, tok)
	eq(t, len(cols), 6, "colunas: 4 padrão + A fazer + Fazendo")
	eq(t, len(cards), 6, "cards no quadro")
	eq(t, cols[cards["Protótipo navegável"]["column_id"].(string)], "Done", "lista Done -> coluna Done existente")
	eq(t, cols[cards["Configurar CI no GitHub Actions"]["column_id"].(string)], "Fazendo", "coluna criada")
	if _, ok := cards["Card arquivado"]; ok {
		t.Fatal("card arquivado não deveria entrar")
	}
	if _, ok := cards["Ideia antiga"]; ok {
		t.Fatal("card de lista arquivada não deveria entrar")
	}
	pal := cards["Definir paleta de cores"]
	due, _ := time.Parse(time.RFC3339, pal["due_at"].(string))
	eq(t, due.UTC().Format(time.RFC3339), "2026-11-20T15:00:00Z", "vencimento (mesmo instante)")
	names := []string{}
	for _, l := range pal["label_ids"].([]any) {
		names = append(names, labels[l.(string)]["name"].(string))
	}
	if len(names) != 2 || !strings.Contains(strings.Join(names, ","), "Design") || !strings.Contains(strings.Join(names, ","), "Verde") {
		t.Fatalf("etiquetas do card: %v", names)
	}
	if !strings.Contains(cards["Escrever roteiro do pitch"]["description"].(string), "- [x] Problema") {
		t.Fatal("checklist na descrição")
	}
	for title, c := range cards {
		if len([]rune(title)) > 200 {
			t.Fatalf("título acima de 200: %d", len([]rune(title)))
		}
		if !strings.HasPrefix(c["card_key"].(string), "TS-") {
			t.Fatalf("card_key: %v", c["card_key"])
		}
	}
	// ordem da origem preservada dentro da coluna (A fazer: paleta, roteiro, título longo)
	if cards["Definir paleta de cores"]["position"].(float64) >= cards["Escrever roteiro do pitch"]["position"].(float64) {
		t.Fatal("ordem dos cards")
	}
	// eventos com actor_type integration e o job no payload
	var n int
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT count(*) FROM board_events WHERE board_id=$1 AND actor_type='integration' AND event_type='card.created'`, id).Scan(&n)
	eq(t, n, 6, "eventos card.created da integração")
}

func TestReimportIsIdempotentAndUpdates(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Reimportar")
	fx := trelloFixture(t)
	e.importAndWait(id, tok, M{"export": fx}) // source omitido + export => arquivo
	job := e.importAndWait(id, tok, M{"export": fx})
	eq(t, stat(job, "cards"), 0, "nada novo")
	eq(t, stat(job, "columns"), 0, "nenhuma coluna nova")
	eq(t, stat(job, "unchanged"), 6, "inalterados")
	_, cards, _ := snapshotOf(e, tok)
	eq(t, len(cards), 6, "sem duplicar")

	// muda no Trello: renomeia um card e move outro para Done
	for _, c := range fx["cards"].([]any) {
		cm := c.(M)
		switch cm["name"] {
		case "Definir paleta de cores":
			cm["name"] = "Definir paleta (v2)"
		case "Revisar contrato da API":
			cm["idList"] = "65a000000000000000000012"
		}
	}
	// exclui um card aqui: não deve voltar
	eq(t, func() int { st, _, _ := e.do("DELETE", "/boards/"+id+"/cards/"+cards["Protótipo navegável"]["id"].(string), nil, tok); return st }(), 204, "excluir")
	job = e.importAndWait(id, tok, M{"export": fx})
	eq(t, stat(job, "updated"), 2, "atualizados")
	eq(t, stat(job, "cards"), 0, "nenhum novo")
	eq(t, stat(job, "skipped"), 3, "2 arquivados + 1 excluído aqui")
	cols, cards, _ := snapshotOf(e, tok)
	if _, ok := cards["Definir paleta (v2)"]; !ok {
		t.Fatal("título atualizado")
	}
	if _, ok := cards["Protótipo navegável"]; ok {
		t.Fatal("card excluído localmente voltou")
	}
	eq(t, cols[cards["Revisar contrato da API"]["column_id"].(string)], "Done", "movido na origem")
}

func TestImportViaTrelloAPI(t *testing.T) {
	e := newEnv(t)
	fx := trelloFixture(t)
	var auth string
	fake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		auth = r.Header.Get("Authorization")
		if !strings.Contains(auth, `oauth_token="tok-ok"`) {
			w.WriteHeader(401)
			return
		}
		switch r.URL.Path {
		case "/1/boards/AbCd1234":
			_ = json.NewEncoder(w).Encode(M{"id": fx["id"], "name": fx["name"], "lists": fx["lists"], "labels": fx["labels"]})
		case "/1/boards/AbCd1234/cards/all":
			_ = json.NewEncoder(w).Encode(fx["cards"])
		case "/1/boards/AbCd1234/checklists":
			_ = json.NewEncoder(w).Encode(fx["checklists"])
		default:
			w.WriteHeader(404)
		}
	}))
	defer fake.Close()
	e.in.Trello.BaseURL = fake.URL

	id, tok, _ := e.newBoard("Via API")
	job := e.importAndWait(id, tok, M{"source": "api", "trello_board_id": "https://trello.com/b/AbCd1234/projeto", "api_key": "k", "token": "tok-ok"})
	eq(t, job["status"].(string), "completed", "status via API")
	eq(t, stat(job, "cards"), 6, "criados via API")
	if !strings.Contains(auth, `oauth_consumer_key="k"`) {
		t.Fatalf("credenciais no header: %q", auth)
	}
	// oauth_code (nome do contrato) também serve; credencial errada => job falha com mensagem
	id2, tok2, _ := e.newBoard("Via API 2")
	job = e.importAndWait(id2, tok2, M{"source": "api", "trello_board_id": "AbCd1234", "api_key": "k", "oauth_code": "errado"})
	eq(t, job["status"].(string), "failed", "credencial errada")
	if !strings.Contains(job["error_summary"].(string), "inválidos") {
		t.Fatalf("erro: %v", job["error_summary"])
	}
}

func TestImportValidationAndPermissions(t *testing.T) {
	b := newEnv(t).rtBoard()
	e := b.e
	_, viewer := b.viewerLink()
	st, _, _ := e.do("POST", "/boards/"+b.id+"/imports/trello", M{"export": trelloFixture(t)}, viewer)
	eq(t, st, 403, "leitor não importa")
	st, p, _ := e.do("POST", "/boards/"+b.id+"/imports/trello", M{"export": M{"foo": 1}}, b.tok)
	eq(t, st, 422, "JSON que não é do Trello")
	if !strings.Contains(p["detail"].(string), "Exportar como JSON") {
		t.Fatalf("mensagem: %v", p["detail"])
	}
	st, _, _ = e.do("POST", "/boards/"+b.id+"/imports/trello", M{"source": "api", "trello_board_id": "AbCd1234"}, b.tok)
	eq(t, st, 422, "API sem credenciais")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/imports/trello", M{"source": "ftp"}, b.tok)
	eq(t, st, 422, "source inválido")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/imports/jira", M{}, b.tok)
	eq(t, st, 501, "Jira é ponto de extensão")
	// um job ativo por quadro
	ctx := context.Background()
	j, err := e.s.CreateImportJob(ctx, b.id, "trello")
	if err != nil {
		t.Fatal(err)
	}
	st, _, _ = e.do("POST", "/boards/"+b.id+"/imports/trello", M{"export": trelloFixture(t)}, b.tok)
	eq(t, st, 409, "importação concorrente")
	_ = e.s.FinishImportJob(ctx, b.id, j.ID, "teste", j.Stats, nil)
	// a lista do quadro mostra os jobs
	st2, _, _ := e.do("GET", "/boards/"+b.id+"/imports", nil, b.tok)
	eq(t, st2, 200, "listar jobs")
	// idempotência: mesma chave não cria dois jobs
	st, j1, _ := e.do("POST", "/boards/"+b.id+"/imports/trello", M{"export": trelloFixture(t)}, b.tok, "Idempotency-Key", "imp-1")
	eq(t, st, 202, "1º")
	e.in.Runner.Wait()
	st, j2, h := e.do("POST", "/boards/"+b.id+"/imports/trello", M{"export": trelloFixture(t)}, b.tok, "Idempotency-Key", "imp-1")
	eq(t, st, 202, "repetição")
	eq(t, j2["id"].(string), j1["id"].(string), "mesmo job")
	eq(t, h.Get("Idempotent-Replay"), "true", "replay")
}

func TestImportProgressOverWebSocket(t *testing.T) {
	b := newEnv(t).rtBoard()
	w := b.e.dial(b.id)
	b.auth(w, b.tok, "outro-cliente", 0)
	st, job, _ := b.e.do("POST", "/boards/"+b.id+"/imports/trello", M{"export": trelloFixture(t)}, b.tok)
	eq(t, st, 202, "importar")
	cards, progress := 0, 0
	var final M
	for i := 0; i < 60 && final == nil; i++ {
		m := w.recv()
		switch m["type"] {
		case "card.created":
			cards++
		case "import.progress":
			progress++
			eq(t, m["data"].(M)["job_id"].(string), job["id"].(string), "job no evento")
		case "toast":
			msg := m["message"].(string)
			if !strings.HasPrefix(msg, "Importação Trello") {
				t.Fatalf("toast por card durante importação: %q", msg)
			}
			final = m
		}
	}
	if final == nil {
		t.Fatal("toast final não chegou")
	}
	eq(t, final["message"].(string), "Importação Trello concluída: 6 cards novos, 0 atualizados", "toast final")
	eq(t, cards, 6, "cards chegaram ao vivo")
	if progress < 3 { // 0%, lote, 100% concluído
		t.Fatalf("progresso: %d eventos", progress)
	}
}

func TestCLITokens(t *testing.T) {
	b := newEnv(t).rtBoard()
	e := b.e
	st, _, _ := e.do("POST", "/boards/"+b.id+"/cli-tokens", M{"name": "Notebook"}, b.tok)
	eq(t, st, 403, "sem admin")
	st, r, _ := e.do("POST", "/boards/"+b.id+"/cli-tokens", M{"name": "Notebook"}, b.tok, "X-Admin-Token", b.admin)
	eq(t, st, 201, "gerar token")
	cli := r["token"].(string)
	eq(t, len(cli), 22, "token base62")

	st, ses, _ := e.do("GET", "/session", nil, cli)
	eq(t, st, 200, "CLI abre a sessão")
	eq(t, ses["role"].(string), "editor", "papel")
	st, card, _ := e.do("POST", "/boards/"+b.id+"/cards", M{"column_id": b.cols[0]["id"], "title": "via terminal"}, cli)
	eq(t, st, 201, "CLI cria card")
	var typ, label string
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT actor_type::text, actor_label FROM board_events WHERE board_id=$1 AND entity_id=$2`, b.id, card["id"]).Scan(&typ, &label)
	eq(t, typ, "cli", "actor_type")
	eq(t, label, "CLI · Notebook", "actor_label")
	var hashed int
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT count(*) FROM cli_tokens WHERE token_hash=$1 AND last_used_at IS NOT NULL`, store.Hash(cli)).Scan(&hashed)
	eq(t, hashed, 1, "só o hash guardado + last_used_at")

	raw := e.rawGet("/boards/"+b.id+"/cli-tokens", b.tok, b.admin)
	if !strings.Contains(string(raw), "Notebook") || strings.Contains(string(raw), cli) {
		t.Fatalf("listagem não deve expor o token: %s", raw)
	}
	st, _, _ = e.do("DELETE", "/boards/"+b.id+"/cli-tokens/"+r["id"].(string), nil, b.tok, "X-Admin-Token", b.admin)
	eq(t, st, 204, "revogar")
	st, _, _ = e.do("GET", "/session", nil, cli)
	eq(t, st, 401, "token revogado")
}

func (e *env) webhook(url, secret, event, delivery string, body []byte) (int, M) {
	e.t.Helper()
	req, _ := http.NewRequest("POST", url, bytes.NewReader(body))
	req.Header.Set("X-GitHub-Event", event)
	req.Header.Set("X-GitHub-Delivery", delivery)
	req.Header.Set("X-Hub-Signature-256", integrations.SignGitHub(secret, body))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	var m M
	_ = json.NewDecoder(resp.Body).Decode(&m)
	return resp.StatusCode, m
}

func prBody(action string, merged bool, number int, title, branch string) []byte {
	raw, _ := json.Marshal(M{"action": action, "number": number, "pull_request": M{"title": title, "merged": merged, "head": M{"ref": branch}}})
	return raw
}

func TestGitHubWebhookAutomation(t *testing.T) {
	b := newEnv(t).rtBoard()
	e := b.e
	adm := []string{"X-Admin-Token", b.admin}
	st, _, _ := e.do("POST", "/boards/"+b.id+"/automation-rules", M{"trigger_event": "github.pull_request.opened", "target_column_id": b.cols[2]["id"]}, b.tok, adm...)
	eq(t, st, 422, "regra sem integração")
	st, gi, _ := e.do("POST", "/boards/"+b.id+"/integrations/github", nil, b.tok, adm...)
	eq(t, st, 201, "integração")
	url, secret := gi["webhook_url"].(string), gi["secret"].(string)
	if !strings.HasPrefix(url, e.srv.URL+"/api/v1/webhooks/github/") || len(secret) < 40 {
		t.Fatalf("webhook: %s %d", url, len(secret))
	}
	var enc []byte
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT credentials_enc FROM integrations WHERE id=$1`, gi["integration"].(M)["id"]).Scan(&enc)
	if bytes.Contains(enc, []byte(secret)) {
		t.Fatal("segredo em claro no banco")
	}
	st, _, _ = e.do("POST", "/boards/"+b.id+"/automation-rules", M{"trigger_event": "github.pull_request.opened", "match_pattern": "TS-(", "target_column_id": b.cols[2]["id"]}, b.tok, adm...)
	eq(t, st, 422, "regex inválida")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/automation-rules", M{"trigger_event": "github.push", "target_column_id": b.cols[2]["id"]}, b.tok, adm...)
	eq(t, st, 422, "gatilho inválido")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/automation-rules", M{"trigger_event": "github.pull_request.opened", "match_pattern": `TS-\d+`, "target_column_id": b.cols[2]["id"]}, b.tok, adm...)
	eq(t, st, 201, "regra PR aberto -> In Progress")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/automation-rules", M{"trigger_event": "github.pull_request.closed", "target_column_id": b.cols[3]["id"]}, b.tok, adm...)
	eq(t, st, 201, "regra merge -> Done (padrão TS-\\d+)")

	card := b.addCard("Tela de login", "")
	key := card["card_key"].(string)

	// assinatura errada
	body := prBody("opened", false, 7, key+" ajusta layout", "feature/x")
	req, _ := http.NewRequest("POST", url, bytes.NewReader(body))
	req.Header.Set("X-GitHub-Event", "pull_request")
	req.Header.Set("X-GitHub-Delivery", b.id+"-d-0")
	req.Header.Set("X-Hub-Signature-256", integrations.SignGitHub("errado", body))
	resp, _ := http.DefaultClient.Do(req)
	eq(t, resp.StatusCode, 401, "assinatura errada")
	resp.Body.Close()

	w := e.dial(b.id)
	b.auth(w, b.tok, "c", e.seqOf(b.id)) // o replay garante o evento mesmo se o webhook chegar antes do hello

	st, r := e.webhook(url, secret, "pull_request", b.id+"-d-1", body)
	eq(t, st, 202, "aceito")
	eq(t, r["status"].(string), "accepted", "status")
	e.in.GitHub.Wait()
	toast := w.until(typ("toast"))
	eq(t, toast["message"].(string), "GitHub PR #7 moveu "+key+" para In Progress", "toast da integração")
	_, cards, _ := snapshotOf(e, b.tok)
	eq(t, cards["Tela de login"]["column_id"].(string), b.cols[2]["id"].(string), "card em In Progress")
	ds, _ := e.s.DeliveryStatus(context.Background(), b.id+"-d-1")
	eq(t, ds, "processed", "entrega processada")

	// reenvio da mesma entrega não reprocessa (move o card de volta e reenvia)
	cardNow := cards["Tela de login"]
	e.do("POST", "/boards/"+b.id+"/cards/"+cardNow["id"].(string)+"/move", M{"column_id": b.cols[0]["id"], "position": 1.0, "version": cardNow["version"]}, b.tok)
	st, r = e.webhook(url, secret, "pull_request", b.id+"-d-1", body)
	eq(t, st, 202, "duplicada aceita")
	eq(t, r["status"].(string), "duplicate", "duplicada")
	e.in.GitHub.Wait()
	_, cards, _ = snapshotOf(e, b.tok)
	eq(t, cards["Tela de login"]["column_id"].(string), b.cols[0]["id"].(string), "duplicada não reprocessa")

	// merge -> Done, branch também conta
	st, _ = e.webhook(url, secret, "pull_request", b.id+"-d-2", prBody("closed", true, 7, "ajusta layout", "feature/"+key))
	eq(t, st, 202, "merge")
	e.in.GitHub.Wait()
	_, cards, _ = snapshotOf(e, b.tok)
	eq(t, cards["Tela de login"]["column_id"].(string), b.cols[3]["id"].(string), "card em Done")
	var at, al string
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT actor_type::text, actor_label FROM board_events WHERE board_id=$1 AND event_type='card.moved' ORDER BY seq DESC LIMIT 1`, b.id).Scan(&at, &al)
	eq(t, at, "integration", "actor_type")
	eq(t, al, "GitHub PR #7", "actor_label")

	// sem regra aplicável / ping => ignored
	e.webhook(url, secret, "ping", b.id+"-d-3", []byte(`{"zen":"ok"}`))
	e.in.GitHub.Wait()
	ds, _ = e.s.DeliveryStatus(context.Background(), b.id+"-d-3")
	eq(t, ds, "ignored", "ping ignorado")

	// integração revogada não aceita mais
	st, _, _ = e.do("DELETE", "/boards/"+b.id+"/integrations/"+gi["integration"].(M)["id"].(string), nil, b.tok, adm...)
	eq(t, st, 204, "revogar integração")
	st, _ = e.webhook(url, secret, "pull_request", b.id+"-d-4", body)
	eq(t, st, 401, "integração revogada")
}

func (e *env) seqOf(boardID string) float64 {
	n, _ := e.s.CurrentSeq(context.Background(), boardID)
	return float64(n)
}
