// Package realtime implementa o Hub WebSocket por quadro (Item 4; Item 5 acrescenta import.progress).
//
// Protocolo (Tabela 5 da Entrega 1):
//
//	cliente -> servidor  {"type":"auth","token":"...","client_id":"..."}  1ª mensagem (senão a conexão é fechada)
//	servidor -> cliente  {"type":"auth_ok","role":"editor|viewer","seq":n}
//	cliente -> servidor  {"type":"hello","last_seq":n}                    pede o que faltou (replay)
//	servidor -> cliente  {"seq":n,"type":"card.moved","actor":{..},"entity":{..},"data":{..},"at":".."}
//	servidor -> cliente  {"type":"toast","seq":n,"message":"Camila moveu TS-3 para Done"}
//	servidor -> cliente  {"type":"resync_required","seq":n}               last_seq inválido/fora da retenção
//	servidor -> cliente  {"type":"presence","count":n}
//	ambos                {"type":"ping"} / {"type":"pong"}
//
// Consistência: eventos só saem DEPOIS do commit (Store.OnCommit). Cada conexão guarda lastSeq e, a cada
// notificação, envia "tudo com seq > lastSeq" sob um lock de escrita: sem lacuna nem duplicata, mesmo que
// o hello e uma nova alteração cheguem ao mesmo tempo.
package realtime

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"sync"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/gorilla/websocket"

	"taskstream/internal/store"
)

const (
	authTimeout   = 10 * time.Second
	idleTimeout   = 75 * time.Second // o cliente envia ping a cada ~25 s
	writeTimeout  = 5 * time.Second
	retentionDays = 30
	maxMessage    = 1 << 20
	CloseUnauth   = 4401
)

type Hub struct {
	s     *store.Store
	mu    sync.RWMutex
	conns map[string]map[*conn]struct{}
	up    websocket.Upgrader
}

// New cria o Hub e o liga aos callbacks do Store.
func New(s *store.Store) *Hub {
	h := &Hub{s: s, conns: map[string]map[*conn]struct{}{}}
	h.up = websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }} // auth é por mensagem, não por origem
	s.OnCommit = h.Publish
	s.OnRevoke = h.Revoke
	return h
}

// Route registra GET /boards/:boardId/ws.
func (h *Hub) Route(v1 *gin.RouterGroup) {
	v1.GET("/boards/:boardId/ws", h.Handle)
}

type conn struct {
	h        *Hub
	boardID  string
	ws       *websocket.Conn
	wmu      sync.Mutex
	role     string
	linkID   string
	clientID string

	lastSeq    int64
	subscribed bool
	closed     bool
}

func (h *Hub) Handle(c *gin.Context) {
	ws, err := h.up.Upgrade(c.Writer, c.Request, nil)
	if err != nil {
		return // Upgrade já respondeu o erro HTTP
	}
	cn := &conn{h: h, boardID: c.Param("boardId"), ws: ws}
	cn.serve()
}

func (cn *conn) serve() {
	defer cn.close(websocket.CloseNormalClosure, "")
	cn.ws.SetReadLimit(maxMessage)

	// 1ª mensagem: auth
	_ = cn.ws.SetReadDeadline(time.Now().Add(authTimeout))
	var first map[string]any
	if err := cn.ws.ReadJSON(&first); err != nil || first["type"] != "auth" {
		cn.close(CloseUnauth, "auth esperado")
		return
	}
	token, _ := first["token"].(string)
	res, err := cn.h.s.ResolveToken(context.Background(), token)
	if err != nil || res.BoardID != cn.boardID {
		cn.close(CloseUnauth, "token inválido")
		return
	}
	cn.role, cn.linkID = res.Role, res.LinkID
	if id, ok := first["client_id"].(string); ok && len(id) <= 64 {
		cn.clientID = id
	}
	seq, _ := cn.h.s.CurrentSeq(context.Background(), cn.boardID)
	cn.send(map[string]any{"type": "auth_ok", "role": cn.role, "seq": seq})
	cn.h.add(cn)
	defer cn.h.remove(cn)

	for {
		_ = cn.ws.SetReadDeadline(time.Now().Add(idleTimeout))
		var m map[string]any
		if err := cn.ws.ReadJSON(&m); err != nil {
			return
		}
		switch m["type"] {
		case "hello":
			cn.onHello(m["last_seq"])
		case "ping":
			cn.send(map[string]any{"type": "pong"})
		}
	}
}

func (cn *conn) onHello(v any) {
	ctx := context.Background()
	cur, _ := cn.h.s.CurrentSeq(ctx, cn.boardID)
	oldest, _ := cn.h.s.OldestSeq(ctx, cn.boardID, retentionDays)
	f, ok := v.(float64)
	last := int64(f)
	if !ok || f != float64(last) || last < 0 || last > cur || last < oldest-1 {
		cn.send(map[string]any{"type": "resync_required", "seq": cur})
		return
	}
	cn.wmu.Lock()
	cn.lastSeq, cn.subscribed = last, true
	cn.wmu.Unlock()
	cn.flush()
}

// flush envia tudo com seq > lastSeq (chamado pelo hello e a cada commit do quadro).
func (cn *conn) flush() {
	cn.wmu.Lock()
	defer cn.wmu.Unlock()
	if cn.closed || !cn.subscribed {
		return
	}
	for {
		evs, err := cn.h.s.EventsAfter(context.Background(), cn.boardID, cn.lastSeq)
		if err != nil {
			log.Printf("realtime: %v", err)
			return
		}
		for _, ev := range evs {
			if cn.writeLocked(ev) != nil {
				return
			}
			cn.lastSeq = ev.Seq
			origin, _ := ev.Data["origin"].(string)
			if msg := toast(ev); msg != "" && (origin == "" || origin != cn.clientID) {
				if cn.writeLocked(map[string]any{"type": "toast", "seq": ev.Seq, "message": msg}) != nil {
					return
				}
			}
		}
		if len(evs) < 1000 {
			return
		}
	}
}

func (cn *conn) writeLocked(v any) error {
	if cn.closed {
		return fmt.Errorf("closed")
	}
	_ = cn.ws.SetWriteDeadline(time.Now().Add(writeTimeout))
	if err := cn.ws.WriteJSON(v); err != nil {
		cn.closed = true
		_ = cn.ws.Close()
		return err
	}
	return nil
}

func (cn *conn) send(v any) {
	cn.wmu.Lock()
	defer cn.wmu.Unlock()
	_ = cn.writeLocked(v)
}

func (cn *conn) close(code int, reason string) {
	cn.wmu.Lock()
	defer cn.wmu.Unlock()
	if cn.closed {
		return
	}
	cn.closed = true
	_ = cn.ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(code, reason), time.Now().Add(time.Second))
	_ = cn.ws.Close()
}

func toast(ev store.Event) string {
	who := ev.Actor.Label
	if _, ok := ev.Data["import_job"]; ok {
		return "" // cards de uma importação: um toast só, no fim (import.progress)
	}
	if ev.Type == "import.progress" {
		st, _ := ev.Data["stats"].(map[string]any)
		n := func(k string) int { f, _ := st[k].(float64); return int(f) }
		switch ev.Data["status"] {
		case "completed":
			return fmt.Sprintf("%s concluída: %d cards novos, %d atualizados", who, n("cards"), n("updated"))
		case "failed":
			msg, _ := ev.Data["error"].(string)
			return fmt.Sprintf("%s falhou: %s", who, msg)
		}
		return ""
	}
	card, _ := ev.Data["card"].(map[string]any)
	key, _ := card["card_key"].(string)
	if key == "" {
		key = "um card"
	}
	switch ev.Type {
	case "card.moved":
		col, _ := ev.Data["to_column_title"].(string)
		return fmt.Sprintf("%s moveu %s para %s", who, key, col)
	case "card.created":
		title, _ := card["title"].(string)
		return fmt.Sprintf("%s criou %s: %s", who, key, title)
	case "card.deleted":
		return who + " excluiu um card"
	case "column.created":
		col, _ := ev.Data["column"].(map[string]any)
		t, _ := col["title"].(string)
		return fmt.Sprintf("%s criou a coluna %s", who, t)
	}
	return ""
}

// ---------------------------------------------------------------- hub

func (h *Hub) add(cn *conn) {
	h.mu.Lock()
	if h.conns[cn.boardID] == nil {
		h.conns[cn.boardID] = map[*conn]struct{}{}
	}
	h.conns[cn.boardID][cn] = struct{}{}
	h.mu.Unlock()
	h.presence(cn.boardID)
}

func (h *Hub) remove(cn *conn) {
	h.mu.Lock()
	if set := h.conns[cn.boardID]; set != nil {
		delete(set, cn)
		if len(set) == 0 {
			delete(h.conns, cn.boardID)
		}
	}
	h.mu.Unlock()
	h.presence(cn.boardID)
}

func (h *Hub) list(boardID string) []*conn {
	h.mu.RLock()
	defer h.mu.RUnlock()
	out := make([]*conn, 0, len(h.conns[boardID]))
	for c := range h.conns[boardID] {
		out = append(out, c)
	}
	return out
}

// Publish é chamado após o commit de uma alteração do quadro.
func (h *Hub) Publish(boardID string) {
	for _, c := range h.list(boardID) {
		go c.flush() // um cliente lento não segura a requisição que gerou o evento
	}
}

func (h *Hub) presence(boardID string) {
	cs := h.list(boardID)
	for _, c := range cs {
		go c.send(map[string]any{"type": "presence", "count": len(cs)})
	}
}

// Revoke derruba as conexões de um link revogado (código 4401).
func (h *Hub) Revoke(boardID, linkID string) {
	for _, c := range h.list(boardID) {
		if c.linkID == linkID {
			go c.close(CloseUnauth, "link revogado")
		}
	}
}

// Count informa quantas conexões estão ativas num quadro (testes/diagnóstico).
func (h *Hub) Count(boardID string) int { return len(h.list(boardID)) }

