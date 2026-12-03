// TaskStream - API: núcleo Kanban (Item 3) + tempo real e links (Item 4) + Trello, CLI e GitHub (Item 5) + correções do Item 6 (rebalanceamento da ordem).
// Go + Gin + PostgreSQL 16.
package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/gin-gonic/gin"

	"taskstream/internal/api"
	"taskstream/internal/integrations"
	"taskstream/internal/realtime"
	"taskstream/internal/store"
)

func env(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func main() {
	ctx := context.Background()
	dsn := env("DATABASE_URL", "postgres://taskstream:taskstream@localhost:55436/taskstream?sslmode=disable")
	var s *store.Store
	var err error
	for i := 0; i < 20; i++ { // espera o container do banco ficar pronto
		if s, err = store.New(ctx, dsn); err == nil {
			break
		}
		log.Printf("aguardando o banco: %v", err)
		time.Sleep(2 * time.Second)
	}
	if err != nil {
		log.Fatal(err)
	}
	if err := s.Migrate(ctx); err != nil {
		log.Fatal(err)
	}
	if err := s.FailInterruptedImports(ctx); err != nil {
		log.Fatal(err)
	}
	a := api.New(s, os.Getenv("PUBLIC_URL"))
	hub := realtime.New(s) // WebSocket por quadro; liga-se ao OnCommit/OnRevoke do Store

	key := os.Getenv("TS_SECRET_KEY") // cifra as credenciais das integrações (integrations.credentials_enc)
	if key == "" {
		key = "taskstream-dev-only-key"
		log.Printf("aviso: TS_SECRET_KEY não definida; usando chave de desenvolvimento")
	}
	in := &api.Integrations{
		Runner: integrations.NewRunner(s, 2),
		Trello: integrations.NewTrelloClient(os.Getenv("TRELLO_API_URL")),
		GitHub: &integrations.GitHubReceiver{S: s, Box: integrations.NewSecretBox(key)},
		APIURL: os.Getenv("API_PUBLIC_URL"),
	}
	addr := ":" + env("PORT", "8086")
	log.Printf("TaskStream API em %s", addr)
	routes := a.Router(api.LinkRoutes, in.Routes, func(v1 *gin.RouterGroup, _ *api.API) { hub.Route(v1) })
	log.Fatal((&http.Server{Addr: addr, Handler: routes, ReadHeaderTimeout: 10 * time.Second}).ListenAndServe())
}
