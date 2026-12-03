package api

import (
	"encoding/json"
	"io"
	"strings"

	"github.com/gin-gonic/gin"

	"taskstream/internal/integrations"
	"taskstream/internal/store"
)

// Integrations agrupa as rotas do Item 5: importação do Trello (RF09) e os pontos de extensão
// de CLI (RF11) e GitHub (RF12).
type Integrations struct {
	Runner *integrations.Runner
	Trello *integrations.TrelloClient
	GitHub *integrations.GitHubReceiver
	APIURL string // endereço público da API (webhook_url); vazio = deduz do request
}

const maxExport = 20 << 20 // 20 MB: exportações grandes do Trello

func (it *Integrations) Routes(v1 *gin.RouterGroup, a *API) {
	b := v1.Group("/boards/:boardId")
	// importação
	b.POST("/imports/trello", a.auth("editor"), a.run(it.importTrello, true))
	b.POST("/imports/jira", a.auth("editor"), a.run(func(*gin.Context) (int, any, error) {
		return 0, nil, store.Err(501, "Jira ainda não disponível", "A importação do Jira usa o mesmo ponto de extensão (integrations.Source) e entra numa próxima versão.")
	}, false))
	b.GET("/imports", a.auth("editor"), a.run(func(c *gin.Context) (int, any, error) {
		l, err := a.S.ListImportJobs(c.Request.Context(), c.Param("boardId"))
		return 200, l, err
	}, false))
	b.GET("/imports/:jobId", a.auth("viewer"), a.run(func(c *gin.Context) (int, any, error) {
		j, err := a.S.GetImportJob(c.Request.Context(), c.Param("boardId"), c.Param("jobId"))
		return 200, j, err
	}, false))

	// CLI (somente administrador gera/revoga)
	b.GET("/cli-tokens", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		l, err := a.S.ListCLITokens(c.Request.Context(), c.Param("boardId"))
		return 200, l, err
	}, false))
	b.POST("/cli-tokens", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		body, err := readBody(c)
		if err != nil {
			return 0, nil, err
		}
		t, token, err := a.S.CreateCLIToken(c.Request.Context(), c.Param("boardId"), body["name"])
		if err != nil {
			return 0, nil, err
		}
		return 201, gin.H{"id": t.ID, "name": t.Name, "token": token, "created_at": t.CreatedAt}, nil
	}, false))
	b.DELETE("/cli-tokens/:tokenId", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		return 204, nil, a.S.RevokeCLIToken(c.Request.Context(), c.Param("boardId"), c.Param("tokenId"))
	}, false))

	// GitHub: integração (segredo do webhook), regras e receptor
	b.GET("/integrations", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		l, err := a.S.ListIntegrations(c.Request.Context(), c.Param("boardId"))
		return 200, l, err
	}, false))
	b.POST("/integrations/github", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		i, secret, err := it.GitHub.NewIntegration(c.Request.Context(), c.Param("boardId"))
		if err != nil {
			return 0, nil, err
		}
		return 201, gin.H{"integration": i, "webhook_url": it.apiBase(c) + "/api/v1/webhooks/github/" + i.ID, "secret": secret}, nil
	}, false))
	b.DELETE("/integrations/:integrationId", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		return 204, nil, a.S.RevokeIntegration(c.Request.Context(), c.Param("boardId"), c.Param("integrationId"))
	}, false))
	b.GET("/automation-rules", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		l, err := a.S.ListRules(c.Request.Context(), c.Param("boardId"))
		return 200, l, err
	}, false))
	b.POST("/automation-rules", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		body, err := readBody(c)
		if err != nil {
			return 0, nil, err
		}
		r, err := a.S.CreateRule(c.Request.Context(), c.Param("boardId"), body)
		return 201, r, err
	}, false))
	b.DELETE("/automation-rules/:ruleId", a.auth("admin"), a.run(func(c *gin.Context) (int, any, error) {
		return 204, nil, a.S.DeleteRule(c.Request.Context(), c.Param("boardId"), c.Param("ruleId"))
	}, false))
	v1.POST("/webhooks/github/:integrationId", it.githubWebhook)
}

func (it *Integrations) apiBase(c *gin.Context) string {
	if it.APIURL != "" {
		return strings.TrimRight(it.APIURL, "/")
	}
	scheme := "http"
	if c.Request.TLS != nil || c.GetHeader("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	return scheme + "://" + c.Request.Host
}

type trelloRequest struct {
	Source        string          `json:"source"` // export | api
	Export        json.RawMessage `json:"export"`
	TrelloBoardID string          `json:"trello_board_id"`
	APIKey        string          `json:"api_key"`
	Token         string          `json:"token"`
	OAuthCode     string          `json:"oauth_code"` // nome do campo no contrato da Entrega 1 (= token do Trello)
}

// importTrello aceita o arquivo exportado (source=export) ou credenciais da API (source=api).
// Responde 202 com o job; o progresso chega pelo WebSocket (evento import.progress).
func (it *Integrations) importTrello(c *gin.Context) (int, any, error) {
	raw, err := io.ReadAll(io.LimitReader(c.Request.Body, maxExport+1))
	if err != nil {
		return 0, nil, store.Invalid("Corpo ilegível.")
	}
	if len(raw) > maxExport {
		return 0, nil, store.Err(413, "Arquivo grande demais", "O limite da exportação do Trello é 20 MB.")
	}
	var req trelloRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return 0, nil, store.Invalid("O corpo deve ser um objeto JSON.")
	}
	var src integrations.Source
	switch {
	case req.Source == "export" || (req.Source == "" && len(req.Export) > 0):
		data, err := integrations.ParseTrelloExport(req.Export)
		if err != nil {
			return 0, nil, err
		}
		src = integrations.Static{Prov: "trello", Label: "Importação Trello", Data: data}
	case req.Source == "api" || req.Source == "":
		tok := req.Token
		if tok == "" {
			tok = req.OAuthCode
		}
		id := integrations.BoardIDFrom(req.TrelloBoardID)
		if id == "" || strings.TrimSpace(req.APIKey) == "" || strings.TrimSpace(tok) == "" {
			return 0, nil, store.Invalid("Envie 'export' (JSON do Trello) ou 'trello_board_id', 'api_key' e 'token'.")
		}
		src = integrations.TrelloAPI{Client: it.Trello, BoardID: id, Key: strings.TrimSpace(req.APIKey), Token: strings.TrimSpace(tok)}
	default:
		return 0, nil, store.Invalid("'source' deve ser 'export' ou 'api'.")
	}
	job, err := it.Runner.Start(c.Request.Context(), c.Param("boardId"), src)
	return 202, job, err
}

func (it *Integrations) githubWebhook(c *gin.Context) {
	body, err := io.ReadAll(io.LimitReader(c.Request.Body, 5<<20))
	if err != nil {
		problem(c, store.Invalid("Corpo ilegível."))
		return
	}
	dup, err := it.GitHub.Receive(c.Request.Context(), c.Param("integrationId"), c.GetHeader("X-GitHub-Event"),
		c.GetHeader("X-GitHub-Delivery"), c.GetHeader("X-Hub-Signature-256"), body)
	if err != nil {
		problem(c, err)
		return
	}
	status := "accepted"
	if dup {
		status = "duplicate"
	}
	c.JSON(202, gin.H{"status": status})
}
