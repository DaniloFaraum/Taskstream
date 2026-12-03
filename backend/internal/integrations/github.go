package integrations

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"strings"
)

// Ponto de extensão do GitHub (RF12). O receptor valida a assinatura, deduplica a entrega e
// transforma o evento em um gatilho ("github.pull_request.opened"/"...closed") com o texto onde
// procurar o código do card (título + branch do PR).

// VerifyGitHub confere X-Hub-Signature-256 = "sha256=" + HMAC-SHA256(corpo, segredo), em tempo constante.
func VerifyGitHub(secret, signature string, body []byte) bool {
	got, ok := strings.CutPrefix(signature, "sha256=")
	if !ok || secret == "" {
		return false
	}
	sig, err := hex.DecodeString(got)
	if err != nil {
		return false
	}
	m := hmac.New(sha256.New, []byte(secret))
	m.Write(body)
	return hmac.Equal(sig, m.Sum(nil))
}

// SignGitHub gera a assinatura no formato do GitHub (usado nos testes e na documentação).
func SignGitHub(secret string, body []byte) string {
	m := hmac.New(sha256.New, []byte(secret))
	m.Write(body)
	return "sha256=" + hex.EncodeToString(m.Sum(nil))
}

// Trigger é o que um evento do GitHub significa para as regras.
type Trigger struct {
	Event string // github.pull_request.opened | github.pull_request.closed
	Text  string // onde procurar o padrão (título + branch)
	Actor string // rótulo no quadro, ex.: "GitHub PR #42"
}

// ParseGitHub interpreta o evento. ok=false: evento sem regra aplicável (ping, PR fechado sem merge...).
func ParseGitHub(event string, body []byte) (Trigger, bool, error) {
	if event != "pull_request" {
		return Trigger{}, false, nil
	}
	var p struct {
		Action      string `json:"action"`
		Number      int    `json:"number"`
		PullRequest struct {
			Title  string `json:"title"`
			Merged bool   `json:"merged"`
			Head   struct {
				Ref string `json:"ref"`
			} `json:"head"`
		} `json:"pull_request"`
	}
	if err := json.Unmarshal(body, &p); err != nil {
		return Trigger{}, false, fmt.Errorf("payload inválido: %w", err)
	}
	t := Trigger{Text: p.PullRequest.Title + " " + p.PullRequest.Head.Ref, Actor: fmt.Sprintf("GitHub PR #%d", p.Number)}
	switch {
	case p.Action == "opened" || p.Action == "reopened":
		t.Event = "github.pull_request.opened"
	case p.Action == "closed" && p.PullRequest.Merged:
		t.Event = "github.pull_request.closed"
	default:
		return Trigger{}, false, nil
	}
	return t, true, nil
}
