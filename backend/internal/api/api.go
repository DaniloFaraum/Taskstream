// Package api expõe os contratos de openapi.yaml (prefixo /api/v1) com Gin.
package api

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strings"
	"sync"

	"github.com/gin-gonic/gin"

	"taskstream/internal/store"
)

type API struct {
	S         *store.Store
	PublicURL string // ex.: https://taskstream.com (vazio = deduz do request)
	idemLocks sync.Map
}

type handler func(c *gin.Context) (int, any, error)

func New(s *store.Store, publicURL string) *API { return &API{S: s, PublicURL: strings.TrimRight(publicURL, "/")} }

// Router monta as rotas. extra permite acrescentar rotas (Item 4: links e WebSocket; Item 5: integrações).
func (a *API) Router(extra ...func(v1 *gin.RouterGroup, a *API)) *gin.Engine {
	gin.SetMode(gin.ReleaseMode)
	r := gin.New()
	r.Use(gin.Recovery(), cors())
	r.GET("/", func(c *gin.Context) { c.JSON(200, gin.H{"name": "TaskStream API", "version": "0.6.0", "docs": "/api/v1"}) })

	v1 := r.Group("/api/v1")
	v1.POST("/boards", a.run(a.createBoard, true))
	v1.GET("/session", a.auth("any"), a.run(a.session, false))

	b := v1.Group("/boards/:boardId")
	b.GET("", a.auth("viewer"), a.run(a.snapshot, false))
	b.PATCH("", a.auth("editor"), a.run(a.patchBoard, false))
	b.POST("/columns", a.auth("editor"), a.run(a.createColumn, true))
	b.PATCH("/columns/:columnId", a.auth("editor"), a.run(a.patchColumn, false))
	b.DELETE("/columns/:columnId", a.auth("editor"), a.run(a.deleteColumn, false))
	b.POST("/cards", a.auth("editor"), a.run(a.createCard, true))
	b.PATCH("/cards/:cardId", a.auth("editor"), a.run(a.patchCard, false))
	b.DELETE("/cards/:cardId", a.auth("editor"), a.run(a.deleteCard, false))
	b.POST("/cards/:cardId/move", a.auth("editor"), a.run(a.moveCard, false))

	for _, fn := range extra {
		fn(v1, a)
	}
	r.NoRoute(func(c *gin.Context) { problem(c, store.Err(404, "Recurso não encontrado", "")) })
	r.NoMethod(func(c *gin.Context) { problem(c, store.Err(405, "Método não permitido", "")) })
	return r
}

// ---------------------------------------------------------------- infraestrutura

func cors() gin.HandlerFunc {
	return func(c *gin.Context) {
		h := c.Writer.Header()
		h.Set("Access-Control-Allow-Origin", "*")
		h.Set("Access-Control-Allow-Methods", "GET,POST,PATCH,DELETE,OPTIONS")
		h.Set("Access-Control-Allow-Headers", "Content-Type,X-Board-Token,X-Admin-Token,If-Match,Idempotency-Key,X-Actor,X-Client-Id")
		h.Set("Access-Control-Expose-Headers", "ETag,Idempotent-Replay")
		if c.Request.Method == http.MethodOptions {
			c.AbortWithStatus(http.StatusNoContent)
			return
		}
		c.Next()
	}
}

func problem(c *gin.Context, err error) {
	var e *store.Error
	if !errors.As(err, &e) {
		log.Printf("erro interno: %v", err)
		e = store.Err(500, "Erro interno", "")
	}
	detail := e.Detail
	if detail == "" {
		detail = e.Title
	}
	c.Header("Content-Type", "application/problem+json; charset=utf-8")
	c.AbortWithStatusJSON(e.Status, gin.H{"type": e.Kind, "title": e.Title, "status": e.Status, "detail": detail})
}

// auth resolve X-Board-Token e confere papel: "any" (qualquer token), "viewer", "editor", "admin".
func (a *API) auth(need string) gin.HandlerFunc {
	return func(c *gin.Context) {
		res, err := a.S.ResolveToken(c.Request.Context(), c.GetHeader("X-Board-Token"))
		if err != nil {
			problem(c, err)
			return
		}
		if id := c.Param("boardId"); id != "" && id != res.BoardID {
			problem(c, store.Err(401, "Token não pertence a este quadro", ""))
			return
		}
		if (need == "editor" || need == "admin") && res.Role != "editor" {
			problem(c, store.Err(403, "Permissão insuficiente", "Este link é somente leitura."))
			return
		}
		if need == "admin" && !a.S.CheckAdmin(c.Request.Context(), res.BoardID, c.GetHeader("X-Admin-Token")) {
			problem(c, store.Err(403, "Requer token de administração", ""))
			return
		}
		if res.Kind == "cli" { // eventos da CLI saem com actor_type 'cli' (RF11)
			c.Request = c.Request.WithContext(store.WithActorType(c.Request.Context(), "cli"))
		}
		c.Set("res", res)
		c.Next()
	}
}

func resolved(c *gin.Context) store.Resolved { return c.MustGet("res").(store.Resolved) }
func actor(c *gin.Context) string {
	v, _ := url.QueryUnescape(c.GetHeader("X-Actor"))
	v = strings.TrimSpace(v)
	if r := []rune(v); len(r) > 40 {
		v = string(r[:40])
	}
	if v == "" {
		if r, ok := c.Get("res"); ok && r.(store.Resolved).Kind == "cli" {
			return "CLI · " + r.(store.Resolved).Name
		}
		return "Alguém"
	}
	return v
}
func origin(c *gin.Context) string {
	o := c.GetHeader("X-Client-Id")
	if len(o) > 64 {
		o = o[:64]
	}
	return o
}

func readBody(c *gin.Context) (map[string]any, error) {
	raw, err := io.ReadAll(io.LimitReader(c.Request.Body, 1<<20))
	if err != nil {
		return nil, store.Invalid("Corpo ilegível.")
	}
	if len(strings.TrimSpace(string(raw))) == 0 {
		return map[string]any{}, nil
	}
	var m map[string]any
	if err := json.Unmarshal(raw, &m); err != nil || m == nil {
		return nil, store.Invalid("O corpo deve ser um objeto JSON.")
	}
	return m, nil
}

// run adapta um handler e, nas rotas de criação (idem=true), aplica Idempotency-Key.
func (a *API) run(h handler, idem bool) gin.HandlerFunc {
	return func(c *gin.Context) {
		key := c.GetHeader("Idempotency-Key")
		if idem && key != "" {
			if len(key) > 80 {
				problem(c, store.Invalid("Idempotency-Key excede 80 caracteres."))
				return
			}
			route := c.Request.Method + " " + c.Request.URL.Path
			// serializa requisições com a mesma chave (instância única; com Redis seria chave distribuída)
			mu, _ := a.idemLocks.LoadOrStore(key+"|"+route, &sync.Mutex{})
			mu.(*sync.Mutex).Lock()
			defer mu.(*sync.Mutex).Unlock()
			if st, body, ok := a.S.IdemGet(c.Request.Context(), key, route); ok {
				c.Header("Idempotent-Replay", "true")
				c.Data(st, "application/json; charset=utf-8", body)
				return
			}
			status, out, err := h(c)
			if err != nil {
				problem(c, err)
				return
			}
			raw, _ := json.Marshal(out)
			a.S.IdemPut(c.Request.Context(), key, route, status, raw)
			c.Data(status, "application/json; charset=utf-8", raw)
			return
		}
		status, out, err := h(c)
		if err != nil {
			problem(c, err)
			return
		}
		if out == nil {
			c.Status(status)
			return
		}
		if v, ok := versionOf(out); ok {
			c.Header("ETag", fmt.Sprintf(`"%d"`, v))
		}
		c.Header("Cache-Control", "no-store")
		c.JSON(status, out)
	}
}

func versionOf(v any) (int, bool) {
	switch t := v.(type) {
	case store.Board:
		return t.Version, true
	case store.Column:
		return t.Version, true
	case store.Card:
		return t.Version, true
	}
	return 0, false
}

func (a *API) baseURL(c *gin.Context) string {
	if a.PublicURL != "" {
		return a.PublicURL
	}
	scheme := "http"
	if c.Request.TLS != nil || c.GetHeader("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	return scheme + "://" + c.Request.Host
}

// ---------------------------------------------------------------- handlers

func (a *API) createBoard(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	r, err := a.S.CreateBoard(c.Request.Context(), origin(c), body["title"])
	if err != nil {
		return 0, nil, err
	}
	return 201, gin.H{"board": r.Board, "editor_url": a.baseURL(c) + "/" + r.Token, "admin_token": r.AdminToken}, nil
}

func (a *API) session(c *gin.Context) (int, any, error) {
	res := resolved(c)
	snap, err := a.S.Snapshot(c.Request.Context(), res.BoardID)
	if err != nil {
		return 0, nil, err
	}
	seq, err := a.S.CurrentSeq(c.Request.Context(), res.BoardID)
	if err != nil {
		return 0, nil, err
	}
	return 200, gin.H{"board_id": res.BoardID, "role": res.Role, "seq": seq, "snapshot": snap}, nil
}

func (a *API) snapshot(c *gin.Context) (int, any, error) {
	snap, err := a.S.Snapshot(c.Request.Context(), c.Param("boardId"))
	return 200, snap, err
}

func (a *API) patchBoard(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	b, err := a.S.PatchBoard(c.Request.Context(), origin(c), c.Param("boardId"), c.GetHeader("If-Match"), actor(c), body)
	return 200, b, err
}

func (a *API) createColumn(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	col, err := a.S.CreateColumn(c.Request.Context(), origin(c), c.Param("boardId"), actor(c), body)
	return 201, col, err
}

func (a *API) patchColumn(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	col, err := a.S.PatchColumn(c.Request.Context(), origin(c), c.Param("boardId"), c.Param("columnId"), c.GetHeader("If-Match"), actor(c), body)
	return 200, col, err
}

func (a *API) deleteColumn(c *gin.Context) (int, any, error) {
	return 204, nil, a.S.DeleteColumn(c.Request.Context(), origin(c), c.Param("boardId"), c.Param("columnId"), actor(c))
}

func (a *API) createCard(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	card, err := a.S.CreateCard(c.Request.Context(), origin(c), c.Param("boardId"), actor(c), body)
	return 201, card, err
}

func (a *API) patchCard(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	card, err := a.S.PatchCard(c.Request.Context(), origin(c), c.Param("boardId"), c.Param("cardId"), c.GetHeader("If-Match"), actor(c), body)
	return 200, card, err
}

func (a *API) deleteCard(c *gin.Context) (int, any, error) {
	return 204, nil, a.S.DeleteCard(c.Request.Context(), origin(c), c.Param("boardId"), c.Param("cardId"), actor(c))
}

func (a *API) moveCard(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	card, err := a.S.MoveCard(c.Request.Context(), origin(c), c.Param("boardId"), c.Param("cardId"), actor(c), body)
	return 200, card, err
}
