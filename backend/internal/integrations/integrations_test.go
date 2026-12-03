package integrations

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"taskstream/internal/store"
)

func fixture(t *testing.T) []byte {
	t.Helper()
	raw, err := os.ReadFile("testdata/trello_export.json")
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func status(err error) int {
	var e *store.Error
	if errors.As(err, &e) {
		return e.Status
	}
	return 0
}

func TestParseTrelloExport(t *testing.T) {
	b, err := ParseTrelloExport(fixture(t))
	if err != nil {
		t.Fatal(err)
	}
	if b.Name != "Projeto TaskStream (Trello)" || len(b.Lists) != 4 || len(b.Cards) != 8 || len(b.Labels) != 4 {
		t.Fatalf("contagens: %q listas=%d cards=%d etiquetas=%d", b.Name, len(b.Lists), len(b.Cards), len(b.Labels))
	}
	names := map[string]string{}
	for _, l := range b.Labels {
		names[l.Name] = l.Color
	}
	// etiqueta sem nome recebe o nome da cor; variações (blue_dark) usam a cor base
	if names["Verde"] != "#61BD4F" || names["Backend"] != "#0079BF" || names["Urgente"] != "#EB5A46" {
		t.Fatalf("etiquetas: %v", names)
	}
	byName := map[string]store.ExtCard{}
	for _, c := range b.Cards {
		byName[c.Name] = c
	}
	c := byName["Definir paleta de cores"]
	if c.Due == nil || !c.Due.Equal(time.Date(2026, 11, 20, 15, 0, 0, 0, time.UTC)) || len(c.LabelIDs) != 2 {
		t.Fatalf("vencimento/etiquetas: %+v", c)
	}
	pitch := byName["Escrever roteiro do pitch"].Desc
	if !strings.Contains(pitch, "Roteiro:\n- [x] Problema\n- [ ] Demonstração") {
		t.Fatalf("checklist na descrição: %q", pitch)
	}
	ci := byName["Configurar CI no GitHub Actions"]
	if ci.Attachments != 2 || !strings.Contains(ci.Desc, "Anexos (Trello):\n- pipeline.pdf: https://") || !strings.Contains(ci.Desc, "- https://github.com/actions") {
		t.Fatalf("anexos: %d %q", ci.Attachments, ci.Desc)
	}
	if !byName["Card arquivado"].Closed || !b.Lists[3].Closed {
		t.Fatal("arquivados devem vir marcados")
	}
}

func TestParseRejectsOtherJSON(t *testing.T) {
	for _, raw := range []string{`{"foo":1}`, `[1,2]`, `não é json`, ``} {
		if _, err := ParseTrelloExport([]byte(raw)); status(err) != 422 {
			t.Fatalf("%q: esperado 422, veio %v", raw, err)
		}
	}
}

func TestFlexPos(t *testing.T) {
	var l []trelloList
	if err := json.Unmarshal([]byte(`[{"id":"a","pos":"top"},{"id":"b","pos":"bottom"},{"id":"c","pos":12.5}]`), &l); err != nil {
		t.Fatal(err)
	}
	if l[0].Pos != 0 || l[1].Pos < 1e14 || l[2].Pos != 12.5 {
		t.Fatalf("pos: %+v", l)
	}
}

func TestBoardIDFrom(t *testing.T) {
	for in, want := range map[string]string{
		"https://trello.com/b/AbCd1234/projeto-taskstream": "AbCd1234",
		"trello.com/b/XyZ98765":                            "XyZ98765",
		"  64f1a2b3c4d5e6f708090a0b ":                      "64f1a2b3c4d5e6f708090a0b",
	} {
		if got := BoardIDFrom(in); got != want {
			t.Fatalf("%q -> %q, esperado %q", in, got, want)
		}
	}
}

// fakeTrello simula a API REST a partir da fixture (mesmos campos do arquivo exportado).
func fakeTrello(t *testing.T, fail429 int32) (*httptest.Server, *int32) {
	t.Helper()
	var b map[string]any
	_ = json.Unmarshal(fixture(t), &b)
	var calls int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := atomic.AddInt32(&calls, 1)
		if n <= fail429 {
			w.WriteHeader(429)
			return
		}
		if r.Header.Get("Authorization") != `OAuth oauth_consumer_key="chave", oauth_token="segredo"` || r.URL.Query().Get("token") != "" {
			w.WriteHeader(401)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/1/boards/AbCd1234":
			_ = json.NewEncoder(w).Encode(map[string]any{"id": b["id"], "name": b["name"], "lists": b["lists"], "labels": b["labels"]})
		case "/1/boards/AbCd1234/cards/all":
			_ = json.NewEncoder(w).Encode(b["cards"])
		case "/1/boards/AbCd1234/checklists":
			_ = json.NewEncoder(w).Encode(b["checklists"])
		default:
			w.WriteHeader(404)
		}
	}))
	t.Cleanup(srv.Close)
	return srv, &calls
}

func TestTrelloAPIWithRetryOn429(t *testing.T) {
	srv, calls := fakeTrello(t, 2)
	c := NewTrelloClient(srv.URL)
	c.Backoff = time.Millisecond
	b, err := c.Fetch(context.Background(), "https://trello.com/b/AbCd1234/x", "chave", "segredo")
	if err != nil {
		t.Fatal(err)
	}
	if len(b.Cards) != 8 || len(b.Lists) != 4 || *calls != 5 { // 2x429 + board + cards + checklists
		t.Fatalf("cards=%d listas=%d chamadas=%d", len(b.Cards), len(b.Lists), *calls)
	}
	if !strings.Contains(b.Cards[1].Desc, "[x] Problema") {
		t.Fatal("checklists vindos da API devem entrar na descrição")
	}
}

func TestTrelloAPIErrors(t *testing.T) {
	srv, _ := fakeTrello(t, 0)
	c := NewTrelloClient(srv.URL)
	c.Backoff = time.Millisecond
	if _, err := c.Fetch(context.Background(), "AbCd1234", "chave", "errado"); status(err) != 422 || !strings.Contains(err.(*store.Error).Detail, "inválidos") {
		t.Fatalf("credencial errada: %v", err)
	}
	if _, err := c.Fetch(context.Background(), "Outro999", "chave", "segredo"); status(err) != 422 {
		t.Fatalf("quadro inexistente: %v", err)
	}
	if _, err := c.Fetch(context.Background(), "a b", "chave", "segredo"); status(err) != 422 {
		t.Fatalf("id inválido: %v", err)
	}
	busy, _ := fakeTrello(t, 100)
	c2 := NewTrelloClient(busy.URL)
	c2.Backoff, c2.Retries = time.Millisecond, 2
	if _, err := c2.Fetch(context.Background(), "AbCd1234", "chave", "segredo"); status(err) != 502 {
		t.Fatalf("429 persistente: %v", err)
	}
}

func TestGitHubSignature(t *testing.T) {
	body := []byte(`{"action":"opened"}`)
	sig := SignGitHub("s3gr3do", body)
	if !VerifyGitHub("s3gr3do", sig, body) {
		t.Fatal("assinatura válida recusada")
	}
	for _, bad := range []struct{ secret, sig, body string }{
		{"outro", sig, string(body)},
		{"s3gr3do", sig, `{"action":"closed"}`},
		{"s3gr3do", strings.TrimPrefix(sig, "sha256="), string(body)},
		{"s3gr3do", "sha256=zz", string(body)},
		{"", sig, string(body)},
	} {
		if VerifyGitHub(bad.secret, bad.sig, []byte(bad.body)) {
			t.Fatalf("assinatura inválida aceita: %+v", bad)
		}
	}
}

func TestParseGitHub(t *testing.T) {
	pr := func(action string, merged bool) []byte {
		raw, _ := json.Marshal(map[string]any{"action": action, "number": 42,
			"pull_request": map[string]any{"title": "TS-3 corrige login", "merged": merged, "head": map[string]any{"ref": "feature/TS-4"}}})
		return raw
	}
	tr, ok, err := ParseGitHub("pull_request", pr("opened", false))
	if err != nil || !ok || tr.Event != "github.pull_request.opened" || tr.Actor != "GitHub PR #42" || !strings.Contains(tr.Text, "feature/TS-4") {
		t.Fatalf("opened: %+v %v %v", tr, ok, err)
	}
	if tr, ok, _ := ParseGitHub("pull_request", pr("closed", true)); !ok || tr.Event != "github.pull_request.closed" {
		t.Fatal("merge deve virar github.pull_request.closed")
	}
	if _, ok, _ := ParseGitHub("pull_request", pr("closed", false)); ok {
		t.Fatal("PR fechado sem merge não dispara regra")
	}
	if _, ok, _ := ParseGitHub("ping", []byte(`{}`)); ok {
		t.Fatal("ping não dispara regra")
	}
	if _, _, err := ParseGitHub("pull_request", []byte(`{`)); err == nil {
		t.Fatal("payload inválido deve falhar")
	}
}

func TestSecretBox(t *testing.T) {
	b := NewSecretBox("k1")
	sealed := b.Seal([]byte("segredo"))
	if strings.Contains(string(sealed), "segredo") {
		t.Fatal("texto em claro no cifrado")
	}
	if p, err := b.Open(sealed); err != nil || string(p) != "segredo" {
		t.Fatalf("abrir: %q %v", p, err)
	}
	if _, err := NewSecretBox("k2").Open(sealed); err == nil {
		t.Fatal("chave errada deve falhar")
	}
	sealed[len(sealed)-1] ^= 1
	if _, err := b.Open(sealed); err == nil {
		t.Fatal("cifrado adulterado deve falhar")
	}
}
