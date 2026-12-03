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

	"github.com/gin-gonic/gin"

	"taskstream/internal/integrations"
	"taskstream/internal/realtime"
	"taskstream/internal/store"
)

type env struct {
	t   *testing.T
	srv *httptest.Server
	s   *store.Store
	hub *realtime.Hub
	in  *Integrations
}

func newEnv(t *testing.T) *env {
	t.Helper()
	dsn := os.Getenv("TS_TEST_DSN")
	if dsn == "" {
		dsn = "postgres://taskstream:taskstream@localhost:55436/taskstream?sslmode=disable"
	}
	s, err := store.New(context.Background(), dsn)
	if err != nil {
		t.Skipf("PostgreSQL indisponível (suba com `docker compose up -d db`): %v", err)
	}
	if err := s.Migrate(context.Background()); err != nil {
		t.Fatal(err)
	}
	hub := realtime.New(s)
	tc := integrations.NewTrelloClient("http://127.0.0.1:1") // trocado pelos testes que simulam a API do Trello
	tc.Backoff = time.Millisecond
	in := &Integrations{
		Runner: integrations.NewRunner(s, 2),
		Trello: tc,
		GitHub: &integrations.GitHubReceiver{S: s, Box: integrations.NewSecretBox("chave-de-teste")},
	}
	srv := httptest.NewServer(New(s, "").Router(LinkRoutes, in.Routes, func(v1 *gin.RouterGroup, _ *API) { hub.Route(v1) }))
	t.Cleanup(func() { in.Runner.Wait(); in.GitHub.Wait(); srv.Close(); s.Pool.Close() })
	return &env{t, srv, s, hub, in}
}

type M = map[string]any

func (e *env) do(method, path string, body any, token string, hdr ...string) (int, M, http.Header) {
	e.t.Helper()
	var rd *bytes.Reader
	if body != nil {
		raw, _ := json.Marshal(body)
		rd = bytes.NewReader(raw)
	} else {
		rd = bytes.NewReader(nil)
	}
	req, _ := http.NewRequest(method, e.srv.URL+"/api/v1"+path, rd)
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("X-Board-Token", token)
	}
	for i := 0; i+1 < len(hdr); i += 2 {
		req.Header.Set(hdr[i], hdr[i+1])
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	var out M
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out, resp.Header
}

func (e *env) newBoard(title string) (id, token string, created M) {
	e.t.Helper()
	st, b, _ := e.do("POST", "/boards", M{"title": title}, "")
	if st != 201 {
		e.t.Fatalf("criar quadro: %d %v", st, b)
	}
	url := b["editor_url"].(string)
	return b["board"].(M)["id"].(string), url[strings.LastIndex(url, "/")+1:], b
}

func (e *env) columns(token string) []M {
	_, ses, _ := e.do("GET", "/session", nil, token)
	var out []M
	for _, c := range ses["snapshot"].(M)["columns"].([]any) {
		out = append(out, c.(M))
	}
	return out
}

func (e *env) cards(token string) []M {
	_, ses, _ := e.do("GET", "/session", nil, token)
	var out []M
	for _, c := range ses["snapshot"].(M)["cards"].([]any) {
		out = append(out, c.(M))
	}
	return out
}

func eq[T comparable](t *testing.T, got, want T, what string) {
	t.Helper()
	if got != want {
		t.Fatalf("%s: obtido %v, esperado %v", what, got, want)
	}
}

func TestCreateAndSession(t *testing.T) {
	e := newEnv(t)
	id, token, b := e.newBoard("Site da Padaria")
	eq(t, len(token), 22, "tamanho do token")
	eq(t, len(b["admin_token"].(string)), 22, "tamanho do admin")
	st, ses, _ := e.do("GET", "/session", nil, token)
	eq(t, st, 200, "session")
	eq(t, ses["role"].(string), "editor", "papel")
	eq(t, ses["board_id"].(string), id, "board_id")
	cols := e.columns(token)
	var names []string
	for _, c := range cols {
		names = append(names, c["title"].(string))
	}
	eq(t, strings.Join(names, ","), "Backlog,To do,In Progress,Done", "colunas padrão")
}

func TestTokensStoredHashed(t *testing.T) {
	e := newEnv(t)
	_, token, b := e.newBoard("Hash")
	var n int
	_ = e.s.Pool.QueryRow(context.Background(),
		`SELECT COUNT(*) FROM boards WHERE token_hash=$1 AND admin_hash=$2`, store.Hash(token), store.Hash(b["admin_token"].(string))).Scan(&n)
	eq(t, n, 1, "hashes gravados")
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT COUNT(*) FROM boards WHERE token_hash=$1 OR admin_hash=$1`, token).Scan(&n)
	eq(t, n, 0, "token em claro não existe no banco")
}

func TestInvalidTokenAndWrongBoard(t *testing.T) {
	e := newEnv(t)
	st, p, h := e.do("GET", "/session", nil, strings.Repeat("x", 22))
	eq(t, st, 401, "token inválido")
	eq(t, p["status"].(float64), 401.0, "problem.status")
	if !strings.HasPrefix(h.Get("Content-Type"), "application/problem+json") {
		t.Fatalf("content-type: %s", h.Get("Content-Type"))
	}
	st, _, _ = e.do("GET", "/session", nil, "")
	eq(t, st, 401, "sem token")
	_, ta, _ := e.newBoard("A")
	idb, _, _ := e.newBoard("B")
	st, _, _ = e.do("GET", "/boards/"+idb, nil, ta)
	eq(t, st, 401, "token de outro quadro")
}

func TestTitleValidation(t *testing.T) {
	e := newEnv(t)
	for _, title := range []any{"", "   ", nil, strings.Repeat("x", 121)} {
		st, _, _ := e.do("POST", "/boards", M{"title": title}, "")
		eq(t, st, 422, "título inválido")
	}
}

func TestIdempotentCreate(t *testing.T) {
	e := newEnv(t)
	k := "idem-" + store.NewToken()
	s1, b1, _ := e.do("POST", "/boards", M{"title": "Idem"}, "", "Idempotency-Key", k)
	s2, b2, h := e.do("POST", "/boards", M{"title": "Idem"}, "", "Idempotency-Key", k)
	eq(t, s1, 201, "1ª")
	eq(t, s2, 201, "2ª")
	eq(t, b1["board"].(M)["id"].(string), b2["board"].(M)["id"].(string), "mesmo quadro")
	eq(t, h.Get("Idempotent-Replay"), "true", "header de replay")
}

func TestColumnsCrudAndOrder(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Cols")
	st, col, _ := e.do("POST", "/boards/"+id+"/columns", M{"title": "Revisão"}, tok)
	eq(t, st, 201, "criar coluna")
	cid := col["id"].(string)
	st, c2, h := e.do("PATCH", "/boards/"+id+"/columns/"+cid, M{"title": "QA", "position": 1500, "wip_limit": 3}, tok, "If-Match", `"1"`)
	eq(t, st, 200, "patch coluna")
	eq(t, c2["version"].(float64), 2.0, "versão")
	eq(t, c2["wip_limit"].(float64), 3.0, "wip")
	eq(t, h.Get("ETag"), `"2"`, "ETag")
	eq(t, e.columns(tok)[1]["title"].(string), "QA", "reordenada entre a 1ª e a 2ª")
	st, _, _ = e.do("PATCH", "/boards/"+id+"/columns/"+cid, M{"title": "X"}, tok, "If-Match", `"1"`)
	eq(t, st, 409, "versão antiga")
	st, _, _ = e.do("DELETE", "/boards/"+id+"/columns/"+cid, nil, tok)
	eq(t, st, 204, "remover")
	st, _, _ = e.do("PATCH", "/boards/"+id+"/columns/not-a-uuid", M{"title": "X"}, tok)
	eq(t, st, 404, "uuid inválido")
}

func TestDeleteColumnWithCards(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("DelCol")
	cid := e.columns(tok)[0]["id"].(string)
	e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "x"}, tok)
	st, _, _ := e.do("DELETE", "/boards/"+id+"/columns/"+cid, nil, tok)
	eq(t, st, 422, "coluna com cards")
}

func TestCardLifecycle(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Cards")
	cid := e.columns(tok)[0]["id"].(string)
	s1, c1, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": " Home "}, tok)
	s2, c2, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "Contato"}, tok)
	eq(t, s1, 201, "card 1")
	eq(t, s2, 201, "card 2")
	eq(t, c1["title"].(string), "Home", "trim")
	eq(t, c1["card_key"].(string), "TS-1", "key 1")
	eq(t, c2["card_key"].(string), "TS-2", "key 2")
	if c1["position"].(float64) >= c2["position"].(float64) {
		t.Fatal("ordem de posição")
	}
	st, up, _ := e.do("PATCH", "/boards/"+id+"/cards/"+c1["id"].(string),
		M{"description": "Layout", "due_at": "2026-11-20T12:00:00Z"}, tok, "If-Match", `"1"`)
	eq(t, st, 200, "patch card")
	eq(t, up["version"].(float64), 2.0, "versão")
	eq(t, up["description"].(string), "Layout", "descrição")
	st, _, _ = e.do("PATCH", "/boards/"+id+"/cards/"+c1["id"].(string), M{"title": "z"}, tok, "If-Match", `"1"`)
	eq(t, st, 409, "409")
	st, _, _ = e.do("PATCH", "/boards/"+id+"/cards/"+c1["id"].(string), M{"due_at": "ontem"}, tok)
	eq(t, st, 422, "data inválida")
	st, _, _ = e.do("DELETE", "/boards/"+id+"/cards/"+c2["id"].(string), nil, tok)
	eq(t, st, 204, "excluir")
	cs := e.cards(tok)
	eq(t, len(cs), 1, "só o ativo")
	st, _, _ = e.do("DELETE", "/boards/"+id+"/cards/"+c2["id"].(string), nil, tok)
	eq(t, st, 404, "excluir de novo")
	var deleted int
	_ = e.s.Pool.QueryRow(context.Background(), `SELECT COUNT(*) FROM cards WHERE id=$1 AND deleted_at IS NOT NULL`, c2["id"]).Scan(&deleted)
	eq(t, deleted, 1, "exclusão lógica preserva a linha")
}

func TestMoveAndReorder(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Move")
	cols := e.columns(tok)
	c0, c2 := cols[0]["id"].(string), cols[2]["id"].(string)
	mk := func(title string) M {
		_, c, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": c0, "title": title}, tok)
		return c
	}
	a, b, c := mk("A"), mk("B"), mk("C")
	mid := (a["position"].(float64) + b["position"].(float64)) / 2
	st, moved, _ := e.do("POST", "/boards/"+id+"/cards/"+c["id"].(string)+"/move", M{"column_id": c0, "position": mid, "version": 1}, tok)
	eq(t, st, 200, "mover")
	eq(t, moved["version"].(float64), 2.0, "versão")
	var order []string
	for _, k := range e.cards(tok) {
		if k["column_id"] == c0 {
			order = append(order, k["title"].(string))
		}
	}
	eq(t, strings.Join(order, ""), "ACB", "ordem após reordenar")
	st, m2, _ := e.do("POST", "/boards/"+id+"/cards/"+a["id"].(string)+"/move", M{"column_id": c2, "position": 1024, "version": 1}, tok)
	eq(t, st, 200, "outra coluna")
	eq(t, m2["column_id"].(string), c2, "coluna destino")
	st, p, _ := e.do("POST", "/boards/"+id+"/cards/"+a["id"].(string)+"/move", M{"column_id": cols[1]["id"], "position": 1, "version": 1}, tok)
	eq(t, st, 409, "versão antiga")
	if !strings.Contains(p["type"].(string), "version-conflict") {
		t.Fatalf("type: %v", p["type"])
	}
	st, _, _ = e.do("POST", "/boards/"+id+"/cards/"+a["id"].(string)+"/move", M{"column_id": "nope", "position": 1, "version": 2}, tok)
	eq(t, st, 404, "coluna inexistente")
	st, _, _ = e.do("POST", "/boards/"+id+"/cards/"+a["id"].(string)+"/move", M{"column_id": cols[1]["id"], "position": 1}, tok)
	eq(t, st, 422, "sem version")
}

func TestWipLimit(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Wip")
	cols := e.columns(tok)
	e.do("PATCH", "/boards/"+id+"/columns/"+cols[1]["id"].(string), M{"wip_limit": 1}, tok)
	st, _, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cols[1]["id"], "title": "1"}, tok)
	eq(t, st, 201, "dentro do limite")
	st, _, _ = e.do("POST", "/boards/"+id+"/cards", M{"column_id": cols[1]["id"], "title": "2"}, tok)
	eq(t, st, 422, "acima do limite")
	_, o, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cols[0]["id"], "title": "3"}, tok)
	st, _, _ = e.do("POST", "/boards/"+id+"/cards/"+o["id"].(string)+"/move", M{"column_id": cols[1]["id"], "position": 5, "version": 1}, tok)
	eq(t, st, 422, "mover para coluna cheia")
}

func TestIdempotentCard(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("IdemCard")
	cid := e.columns(tok)[0]["id"].(string)
	k := "k-" + store.NewToken()
	_, a, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "x"}, tok, "Idempotency-Key", k)
	_, b, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "x"}, tok, "Idempotency-Key", k)
	eq(t, a["id"].(string), b["id"].(string), "mesmo card")
	eq(t, len(e.cards(tok)), 1, "um único card")
}

func TestEventsSequentialAndTransactional(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Eventos")
	cid := e.columns(tok)[0]["id"].(string)
	e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "x"}, tok)
	e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": ""}, tok) // 422: não gera evento
	evs, err := e.s.EventsAfter(context.Background(), id, 0)
	if err != nil {
		t.Fatal(err)
	}
	eq(t, len(evs), 2, "eventos")
	eq(t, evs[0].Type, "board.created", "1º")
	eq(t, evs[1].Type, "card.created", "2º")
	eq(t, evs[1].Seq, int64(2), "seq")
	_, ses, _ := e.do("GET", "/session", nil, tok)
	eq(t, ses["seq"].(float64), 2.0, "seq na sessão")
}

func TestConcurrentWritesKeepSeqUnique(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Concorrência")
	cid := e.columns(tok)[0]["id"].(string)
	done := make(chan int, 20)
	for i := 0; i < 20; i++ {
		go func() {
			st, _, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "c"}, tok)
			done <- st
		}()
	}
	for i := 0; i < 20; i++ {
		eq(t, <-done, 201, "criação concorrente")
	}
	evs, _ := e.s.EventsAfter(context.Background(), id, 0)
	eq(t, len(evs), 21, "21 eventos")
	for i, ev := range evs {
		eq(t, ev.Seq, int64(i+1), "seq contínuo")
	}
	keys := map[string]bool{}
	for _, c := range e.cards(tok) {
		keys[c["card_key"].(string)] = true
	}
	eq(t, len(keys), 20, "card_keys únicos")
}

func TestPersistenceAcrossRestart(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Persistente")
	cid := e.columns(tok)[0]["id"].(string)
	e.do("POST", "/boards/"+id+"/cards", M{"column_id": cid, "title": "sobrevive"}, tok)
	// novo pool + novo servidor sobre o mesmo banco = "reinício" da API
	e2 := newEnv(t)
	st, ses, _ := e2.do("GET", "/session", nil, tok)
	eq(t, st, 200, "sessão após reinício")
	snap := ses["snapshot"].(M)
	eq(t, snap["board"].(M)["title"].(string), "Persistente", "título")
	eq(t, snap["cards"].([]any)[0].(M)["title"].(string), "sobrevive", "card")
}

func TestPatchBoardTitle(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Antigo")
	st, r, _ := e.do("PATCH", "/boards/"+id, M{"title": "Novo"}, tok, "If-Match", `"1"`)
	eq(t, st, 200, "patch")
	eq(t, r["title"].(string), "Novo", "título")
	eq(t, r["version"].(float64), 2.0, "versão")
	st, _, _ = e.do("PATCH", "/boards/"+id, M{"title": "Outro"}, tok, "If-Match", `"1"`)
	eq(t, st, 409, "conflito")
}

func TestCORSPreflight(t *testing.T) {
	e := newEnv(t)
	req, _ := http.NewRequest("OPTIONS", e.srv.URL+"/api/v1/boards", nil)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	eq(t, resp.StatusCode, 204, "preflight")
	if !strings.Contains(resp.Header.Get("Access-Control-Allow-Headers"), "X-Board-Token") {
		t.Fatal("CORS sem X-Board-Token")
	}
}
