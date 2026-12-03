package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type wsc struct {
	t *testing.T
	c *websocket.Conn
}

func (e *env) dial(boardID string) *wsc {
	e.t.Helper()
	url := "ws" + strings.TrimPrefix(e.srv.URL, "http") + "/api/v1/boards/" + boardID + "/ws"
	c, _, err := websocket.DefaultDialer.Dial(url, nil)
	if err != nil {
		e.t.Fatalf("dial: %v", err)
	}
	w := &wsc{e.t, c}
	e.t.Cleanup(func() { c.Close() })
	return w
}

func (w *wsc) send(v any) {
	w.t.Helper()
	if err := w.c.WriteJSON(v); err != nil {
		w.t.Fatalf("write: %v", err)
	}
}

// recv lê a próxima mensagem; um fechamento vira {"closed": código}.
func (w *wsc) recv() M {
	w.t.Helper()
	_ = w.c.SetReadDeadline(time.Now().Add(5 * time.Second))
	var m M
	if err := w.c.ReadJSON(&m); err != nil {
		var ce *websocket.CloseError
		if errors.As(err, &ce) {
			return M{"closed": float64(ce.Code)}
		}
		w.t.Fatalf("recv: %v", err)
	}
	return m
}

func (w *wsc) until(pred func(M) bool) M {
	w.t.Helper()
	for i := 0; i < 30; i++ {
		if m := w.recv(); pred(m) {
			return m
		}
	}
	w.t.Fatal("mensagem esperada não chegou")
	return nil
}

func (e *env) rawGet(path, token, admin string) []byte {
	e.t.Helper()
	req, _ := http.NewRequest("GET", e.srv.URL+"/api/v1"+path, nil)
	req.Header.Set("X-Board-Token", token)
	req.Header.Set("X-Admin-Token", admin)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	return raw
}

func typ(s string) func(M) bool { return func(m M) bool { return m["type"] == s } }

type rtBoard struct {
	e     *env
	id    string
	tok   string
	admin string
	cols  []M
}

func (e *env) rtBoard() rtBoard {
	id, tok, b := e.newBoard("RT")
	return rtBoard{e, id, tok, b["admin_token"].(string), e.columns(tok)}
}

func (b rtBoard) auth(w *wsc, token, client string, lastSeq float64) M {
	w.send(M{"type": "auth", "token": token, "client_id": client})
	ok := w.recv()
	if ok["type"] == "auth_ok" && lastSeq >= 0 {
		w.send(M{"type": "hello", "last_seq": lastSeq})
	}
	return ok
}

func (b rtBoard) addCard(title, token string, hdr ...string) M {
	if token == "" {
		token = b.tok
	}
	_, c, _ := b.e.do("POST", "/boards/"+b.id+"/cards", M{"column_id": b.cols[0]["id"], "title": title}, token, hdr...)
	return c
}

func (b rtBoard) viewerLink() (M, string) {
	st, r, _ := b.e.do("POST", "/boards/"+b.id+"/links", M{"role": "viewer", "label": "Cliente"}, b.tok, "X-Admin-Token", b.admin)
	eq(b.e.t, st, 201, "criar link")
	url := r["url"].(string)
	return r["link"].(M), url[strings.LastIndex(url, "/")+1:]
}

func TestWSHandshakeAndAuth(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	w := e.dial(b.id)
	ok := b.auth(w, b.tok, "c1", 0)
	eq(t, ok["type"].(string), "auth_ok", "auth_ok")
	eq(t, ok["role"].(string), "editor", "papel")
}

func TestWSRejectsBadTokens(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	w := e.dial(b.id)
	eq(t, b.auth(w, strings.Repeat("z", 22), "", -1)["closed"].(float64), 4401.0, "token inválido")
	_, other, _ := e.newBoard("Outro")
	w2 := e.dial(b.id)
	eq(t, b.auth(w2, other, "", -1)["closed"].(float64), 4401.0, "token de outro quadro")
	w3 := e.dial(b.id)
	w3.send(M{"type": "hello", "last_seq": 0})
	eq(t, w3.recv()["closed"].(float64), 4401.0, "sem auth")
}

func TestWSBroadcastBetweenClients(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	a, c := e.dial(b.id), e.dial(b.id)
	b.auth(a, b.tok, "a", 0)
	b.auth(c, b.tok, "b", 0)
	a.until(func(m M) bool { return m["type"] == "presence" && m["count"] == 2.0 })
	card := b.addCard("Home", "", "X-Client-Id", "a", "X-Actor", "Lucas")
	ev := c.until(typ("card.created"))
	eq(t, ev["entity"].(M)["id"].(string), card["id"].(string), "entity.id")
	eq(t, ev["actor"].(M)["label"].(string), "Lucas", "actor")
	toast := c.until(typ("toast"))
	eq(t, toast["message"].(string), "Lucas criou TS-1: Home", "toast")
	// o autor recebe o evento mas NÃO o toast da própria ação
	a.until(typ("card.created"))
	a.send(M{"type": "ping"})
	got := a.until(func(m M) bool { return m["type"] == "pong" || m["type"] == "toast" })
	eq(t, got["type"].(string), "pong", "autor sem toast")
}

func TestWSMoveEventAndToast(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	a := e.dial(b.id)
	b.auth(a, b.tok, "a", 0)
	card := b.addCard("Tela", "", "X-Client-Id", "a")
	a.until(typ("card.created"))
	e.do("POST", "/boards/"+b.id+"/cards/"+card["id"].(string)+"/move",
		M{"column_id": b.cols[3]["id"], "position": 10, "version": 1}, b.tok, "X-Client-Id", "outro", "X-Actor", "Camila")
	ev := a.until(typ("card.moved"))
	eq(t, ev["data"].(M)["card"].(M)["column_id"].(string), b.cols[3]["id"].(string), "coluna destino")
	eq(t, a.until(typ("toast"))["message"].(string), "Camila moveu TS-1 para Done", "toast")
}

func TestWSReplayAfterReconnect(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	a := e.dial(b.id)
	b.auth(a, b.tok, "a", 0)
	b.addCard("1", "")
	ev1 := a.until(typ("card.created"))
	a.c.Close() // cai a conexão
	b.addCard("2", "")
	b.addCard("3", "")
	r := e.dial(b.id)
	b.auth(r, b.tok, "a", ev1["seq"].(float64))
	var seqs []float64
	for len(seqs) < 2 {
		if m := r.recv(); m["type"] == "card.created" {
			seqs = append(seqs, m["seq"].(float64))
		}
	}
	eq(t, seqs[0], ev1["seq"].(float64)+1, "1º do replay")
	eq(t, seqs[1], ev1["seq"].(float64)+2, "2º do replay (sem lacuna nem repetir)")
}

func TestWSResyncWhenLastSeqAhead(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	w := e.dial(b.id)
	b.auth(w, b.tok, "a", 9999)
	eq(t, w.until(typ("resync_required"))["type"].(string), "resync_required", "resync")
}

func TestWSHelloZeroReplaysHistory(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	b.addCard("x", "")
	w := e.dial(b.id)
	b.auth(w, b.tok, "a", 0)
	var types []string
	for len(types) < 2 {
		if m := w.recv(); m["seq"] != nil && m["type"] != "toast" {
			types = append(types, m["type"].(string))
		}
	}
	eq(t, strings.Join(types, ","), "board.created,card.created", "histórico")
}

func TestWSNoDuplicatesUnderConcurrentWrites(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	w := e.dial(b.id)
	b.auth(w, b.tok, "w", 0)
	done := make(chan struct{})
	for i := 0; i < 15; i++ {
		go func() { b.addCard("c", "", "X-Client-Id", "w"); done <- struct{}{} }()
	}
	for i := 0; i < 15; i++ {
		<-done
	}
	var last float64
	for last < 16 { // board.created + 15 cards
		m := w.recv()
		if m["seq"] == nil || m["type"] == "toast" {
			continue
		}
		s := m["seq"].(float64)
		eq(t, s, last+1, "seq contínuo e sem repetição")
		last = s
	}
}

// ---------------------------------------------------------------- compartilhamento somente leitura

func TestViewerLinkIsReadOnly(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	link, vt := b.viewerLink()
	eq(t, link["role"].(string), "viewer", "papel do link")
	st, ses, _ := e.do("GET", "/session", nil, vt)
	eq(t, st, 200, "sessão do leitor")
	eq(t, ses["role"].(string), "viewer", "papel")
	eq(t, len(ses["snapshot"].(M)["columns"].([]any)), 4, "colunas visíveis")
	cid := b.cols[0]["id"]
	for _, c := range []struct {
		m, p string
		body M
	}{
		{"POST", "/boards/" + b.id + "/cards", M{"column_id": cid, "title": "x"}},
		{"POST", "/boards/" + b.id + "/columns", M{"title": "x"}},
		{"PATCH", "/boards/" + b.id, M{"title": "x"}},
	} {
		st, _, _ := e.do(c.m, c.p, c.body, vt)
		eq(t, st, 403, c.m+" "+c.p)
	}
	// nem com o token de administração um leitor gerencia links
	st, _, _ = e.do("GET", "/boards/"+b.id+"/links", nil, vt, "X-Admin-Token", b.admin)
	eq(t, st, 403, "listar links como leitor")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/links", M{"role": "viewer"}, vt, "X-Admin-Token", b.admin)
	eq(t, st, 403, "criar link como leitor")
	// o leitor consegue ler o snapshot do quadro
	st, _, _ = e.do("GET", "/boards/"+b.id, nil, vt)
	eq(t, st, 200, "snapshot como leitor")
}

func TestLinksNeedAdminAndOnlyViewer(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	st, _, _ := e.do("POST", "/boards/"+b.id+"/links", M{"role": "viewer"}, b.tok)
	eq(t, st, 403, "sem token de admin")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/links", M{"role": "viewer"}, b.tok, "X-Admin-Token", strings.Repeat("a", 22))
	eq(t, st, 403, "admin errado")
	st, _, _ = e.do("POST", "/boards/"+b.id+"/links", M{"role": "editor"}, b.tok, "X-Admin-Token", b.admin)
	eq(t, st, 422, "link de edição não pode ser gerado")
	b.viewerLink()
	st2, _, _ := e.do("GET", "/boards/"+b.id+"/links", nil, b.tok, "X-Admin-Token", b.admin)
	eq(t, st2, 200, "listar")
	// o token do link nunca volta na listagem
	var raw []any
	resp := e.rawGet("/boards/"+b.id+"/links", b.tok, b.admin)
	_ = json.Unmarshal(resp, &raw)
	eq(t, len(raw), 1, "1 link")
	if strings.Contains(strings.ToLower(string(resp)), "token") {
		t.Fatalf("listagem expõe token: %s", resp)
	}
}

func TestViewerReceivesRealtime(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	_, vt := b.viewerLink()
	v := e.dial(b.id)
	eq(t, b.auth(v, vt, "v", 0)["role"].(string), "viewer", "papel no WS")
	b.addCard("Para o cliente", "")
	ev := v.until(typ("card.created"))
	eq(t, ev["data"].(M)["card"].(M)["title"].(string), "Para o cliente", "título")
}

func TestRevokeLinkBlocksHTTPAndDropsWebSocket(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	link, vt := b.viewerLink()
	v := e.dial(b.id)
	b.auth(v, vt, "v", 0)
	v.until(typ("presence"))
	st, _, _ := e.do("DELETE", "/boards/"+b.id+"/links/"+link["id"].(string), nil, b.tok, "X-Admin-Token", b.admin)
	eq(t, st, 204, "revogar")
	eq(t, v.until(func(m M) bool { return m["closed"] != nil })["closed"].(float64), 4401.0, "WS derrubado")
	st, _, _ = e.do("GET", "/session", nil, vt)
	eq(t, st, 401, "HTTP após revogar")
	w2 := e.dial(b.id)
	eq(t, b.auth(w2, vt, "", -1)["closed"].(float64), 4401.0, "reconectar com link revogado")
	st, _, _ = e.do("GET", "/session", nil, b.tok)
	eq(t, st, 200, "link principal segue válido")
	st, _, _ = e.do("DELETE", "/boards/"+b.id+"/links/"+link["id"].(string), nil, b.tok, "X-Admin-Token", b.admin)
	eq(t, st, 204, "revogar de novo é idempotente")
	st, _, _ = e.do("DELETE", "/boards/"+b.id+"/links/nope", nil, b.tok, "X-Admin-Token", b.admin)
	eq(t, st, 404, "link inexistente")
}

func TestPresenceCountDrops(t *testing.T) {
	e := newEnv(t)
	b := e.rtBoard()
	a, c := e.dial(b.id), e.dial(b.id)
	b.auth(a, b.tok, "a", 0)
	b.auth(c, b.tok, "b", 0)
	a.until(func(m M) bool { return m["type"] == "presence" && m["count"] == 2.0 })
	c.c.Close()
	a.until(func(m M) bool { return m["type"] == "presence" && m["count"] == 1.0 })
}
