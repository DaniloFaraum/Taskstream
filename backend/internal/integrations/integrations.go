// Package integrations reúne as integrações do MVP (Item 5).
//
// Pontos de extensão:
//   - Source: qualquer origem de importação (Trello implementado; Jira entra implementando Source);
//   - Runner: executa importações como jobs assíncronos (import_jobs) e publica o progresso;
//   - GitHubReceiver: webhook assinado + deduplicação + regras de automação (RF12);
//   - tokens de CLI ficam no store (cli.go) e a CLI de exemplo em cmd/tscli (RF11).
package integrations

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"regexp"
	"sync"
	"time"

	"taskstream/internal/store"
)

// Source produz o modelo neutro (store.ExtBoard) a partir de uma origem externa.
type Source interface {
	Provider() string // valor de provider_type: trello | jira
	Actor() string    // rótulo dos eventos no quadro, ex.: "Importação Trello"
	Load(ctx context.Context) (*store.ExtBoard, error)
}

// Static é uma origem já carregada (arquivo exportado, validado antes de criar o job).
type Static struct {
	Prov, Label string
	Data        *store.ExtBoard
}

func (s Static) Provider() string                                { return s.Prov }
func (s Static) Actor() string                                   { return s.Label }
func (s Static) Load(context.Context) (*store.ExtBoard, error) { return s.Data, nil }

// TrelloAPI busca o quadro na API do Trello quando o job roda. Credenciais ficam só na memória do job.
type TrelloAPI struct {
	Client             *TrelloClient
	BoardID, Key, Token string
}

func (t TrelloAPI) Provider() string { return "trello" }
func (t TrelloAPI) Actor() string    { return "Importação Trello" }
func (t TrelloAPI) Load(ctx context.Context) (*store.ExtBoard, error) {
	return t.Client.Fetch(ctx, t.BoardID, t.Key, t.Token)
}

// ---------------------------------------------------------------- jobs

type Runner struct {
	S       *store.Store
	Timeout time.Duration
	sem     chan struct{}
	wg      sync.WaitGroup
}

// NewRunner limita quantas importações rodam ao mesmo tempo (as demais esperam na fila).
func NewRunner(s *store.Store, parallel int) *Runner {
	return &Runner{S: s, Timeout: 10 * time.Minute, sem: make(chan struct{}, parallel)}
}

// Start cria o job (202 para o cliente) e o executa em segundo plano.
func (r *Runner) Start(ctx context.Context, boardID string, src Source) (store.ImportJob, error) {
	job, err := r.S.CreateImportJob(ctx, boardID, src.Provider())
	if err != nil {
		return job, err
	}
	r.wg.Add(1)
	go func() {
		defer r.wg.Done()
		r.sem <- struct{}{}
		defer func() { <-r.sem }()
		ctx, cancel := context.WithTimeout(context.Background(), r.Timeout)
		defer cancel()
		_ = r.S.StartImportJob(ctx, job.ID)
		var st store.ImportStats
		data, err := src.Load(ctx)
		if err == nil {
			st, err = r.S.ApplyImport(ctx, boardID, job.ID, src.Provider(), src.Actor(), data)
		}
		if errors.Is(err, context.DeadlineExceeded) {
			err = store.Err(504, "Tempo esgotado", "A importação demorou demais; o que já entrou foi mantido. Importe de novo para completar.")
		}
		if err != nil {
			log.Printf("importação %s: %v", job.ID, err)
		}
		if ferr := r.S.FinishImportJob(context.Background(), boardID, job.ID, src.Actor(), st, err); ferr != nil {
			log.Printf("importação %s: finalizar: %v", job.ID, ferr)
		}
	}()
	return job, nil
}

// Wait aguarda os jobs em andamento (testes e desligamento).
func (r *Runner) Wait() { r.wg.Wait() }

// ---------------------------------------------------------------- GitHub

type GitHubReceiver struct {
	S   *store.Store
	Box *SecretBox
	wg  sync.WaitGroup
}

type githubCreds struct {
	WebhookSecret string `json:"webhook_secret"`
}

// NewGitHubIntegration gera o segredo do webhook e guarda só a versão cifrada.
func (g *GitHubReceiver) NewIntegration(ctx context.Context, boardID string) (store.Integration, string, error) {
	secret := store.NewToken() + store.NewToken()
	raw, _ := json.Marshal(githubCreds{secret})
	i, err := g.S.CreateIntegration(ctx, boardID, "github", g.Box.Seal(raw))
	return i, secret, err
}

// Receive valida e registra a entrega. duplicate=true: já recebida, não reprocessa (o GitHub reenvia em falhas).
func (g *GitHubReceiver) Receive(ctx context.Context, integrationID, event, delivery, signature string, body []byte) (duplicate bool, err error) {
	boardID, enc, err := g.S.ActiveIntegration(ctx, integrationID, "github")
	if err != nil {
		return false, store.Err(401, "Assinatura inválida", "")
	}
	plain, err := g.Box.Open(enc)
	var creds githubCreds
	if err == nil {
		err = json.Unmarshal(plain, &creds)
	}
	if err != nil || !VerifyGitHub(creds.WebhookSecret, signature, body) {
		return false, store.Err(401, "Assinatura inválida", "X-Hub-Signature-256 não confere com o segredo da integração.")
	}
	if delivery == "" || len(delivery) > 100 || event == "" {
		return false, store.Invalid("Headers X-GitHub-Event e X-GitHub-Delivery são obrigatórios.")
	}
	fresh, err := g.S.RecordDelivery(ctx, delivery, "github", boardID, event)
	if err != nil || !fresh {
		return !fresh, err
	}
	g.wg.Add(1)
	go func() { // responde 202 já; o processamento segue em segundo plano
		defer g.wg.Done()
		status, msg := g.process(context.Background(), boardID, integrationID, event, body)
		if err := g.S.FinishDelivery(context.Background(), delivery, status, msg); err != nil {
			log.Printf("webhook %s: %v", delivery, err)
		}
	}()
	return false, nil
}

func (g *GitHubReceiver) process(ctx context.Context, boardID, integrationID, event string, body []byte) (status, msg string) {
	trig, ok, err := ParseGitHub(event, body)
	if err != nil {
		return "failed", err.Error()
	}
	if !ok {
		return "ignored", ""
	}
	rules, err := g.S.RulesFor(ctx, integrationID, trig.Event)
	if err != nil {
		return "failed", err.Error()
	}
	moved := 0
	for _, r := range rules {
		rx, err := regexp.Compile(r.MatchPattern)
		if err != nil {
			continue
		}
		for _, key := range rx.FindAllString(trig.Text, 10) {
			ok, err := g.S.MoveByKey(ctx, boardID, key, r.TargetColumnID, trig.Actor)
			if err != nil {
				return "failed", err.Error()
			}
			if ok {
				moved++
			}
		}
	}
	if moved == 0 {
		return "ignored", ""
	}
	return "processed", ""
}

func (g *GitHubReceiver) Wait() { g.wg.Wait() }
