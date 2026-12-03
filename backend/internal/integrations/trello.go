package integrations

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"taskstream/internal/store"
)

// ---------------------------------------------------------------- formato do Trello
//
// O mesmo formato serve para as duas origens:
//   - arquivo exportado pelo Trello (Menu do quadro > Imprimir, exportar e compartilhar > Exportar como JSON);
//   - API REST (GET /1/boards/{id}, /cards, /checklists), que devolve os mesmos campos.

type trelloBoard struct {
	ID         string            `json:"id"`
	Name       string            `json:"name"`
	Lists      []trelloList      `json:"lists"`
	Cards      []trelloCard      `json:"cards"`
	Labels     []trelloLabel     `json:"labels"`
	Checklists []trelloChecklist `json:"checklists"`
}

type trelloList struct {
	ID     string  `json:"id"`
	Name   string  `json:"name"`
	Closed bool    `json:"closed"`
	Pos    flexPos `json:"pos"`
}

type trelloLabel struct {
	ID    string  `json:"id"`
	Name  string  `json:"name"`
	Color *string `json:"color"`
}

type trelloCard struct {
	ID           string             `json:"id"`
	Name         string             `json:"name"`
	Desc         string             `json:"desc"`
	Closed       bool               `json:"closed"`
	IDList       string             `json:"idList"`
	Pos          flexPos            `json:"pos"`
	Due          *string            `json:"due"`
	DueComplete  bool               `json:"dueComplete"`
	IDLabels     []string           `json:"idLabels"`
	IDChecklists []string           `json:"idChecklists"`
	Attachments  []trelloAttachment `json:"attachments"`
}

type trelloAttachment struct {
	Name string `json:"name"`
	URL  string `json:"url"`
}

type trelloChecklist struct {
	ID         string `json:"id"`
	IDCard     string `json:"idCard"`
	Name       string `json:"name"`
	Pos        flexPos `json:"pos"`
	CheckItems []struct {
		Name  string  `json:"name"`
		State string  `json:"state"`
		Pos   flexPos `json:"pos"`
	} `json:"checkItems"`
}

// flexPos aceita pos numérico ou as strings "top"/"bottom" que o Trello às vezes devolve.
type flexPos float64

func (p *flexPos) UnmarshalJSON(b []byte) error {
	var f float64
	if err := json.Unmarshal(b, &f); err == nil {
		*p = flexPos(f)
		return nil
	}
	var s string
	if err := json.Unmarshal(b, &s); err == nil {
		switch s {
		case "top":
			*p = 0
		case "bottom":
			*p = 1e15
		default:
			f, _ = strconv.ParseFloat(s, 64)
			*p = flexPos(f)
		}
	}
	return nil
}

// Cores do Trello -> hex (labels.color exige #RRGGBB) e nome em português quando a etiqueta não tem nome.
var trelloColors = map[string][2]string{
	"green": {"#61BD4F", "Verde"}, "yellow": {"#F2D600", "Amarelo"}, "orange": {"#FF9F1A", "Laranja"},
	"red": {"#EB5A46", "Vermelho"}, "purple": {"#C377E0", "Roxo"}, "blue": {"#0079BF", "Azul"},
	"sky": {"#00C2E0", "Céu"}, "lime": {"#51E898", "Lima"}, "pink": {"#FF78CB", "Rosa"}, "black": {"#344563", "Preto"},
}

func labelColor(c *string) (hex, name string) {
	if c == nil || *c == "" {
		return "#B6BBBF", "Sem cor"
	}
	base := strings.Split(*c, "_")[0] // variações novas: green_dark, red_light...
	if v, ok := trelloColors[base]; ok {
		return v[0], v[1]
	}
	return "#B6BBBF", *c
}

// ParseTrelloExport lê o JSON exportado pelo Trello e converte para o modelo neutro.
func ParseTrelloExport(raw []byte) (*store.ExtBoard, error) {
	var b trelloBoard
	if err := json.Unmarshal(raw, &b); err != nil {
		return nil, store.Invalid("O arquivo não é um JSON exportado do Trello.")
	}
	if len(b.Lists) == 0 && len(b.Cards) == 0 {
		return nil, store.Invalid("O JSON não tem listas nem cards do Trello (use Menu > Imprimir, exportar e compartilhar > Exportar como JSON).")
	}
	return convert(&b), nil
}

func convert(b *trelloBoard) *store.ExtBoard {
	out := &store.ExtBoard{Name: b.Name}
	for _, l := range b.Lists {
		out.Lists = append(out.Lists, store.ExtList{ID: l.ID, Name: l.Name, Pos: float64(l.Pos), Closed: l.Closed})
	}
	for _, l := range b.Labels {
		hex, cname := labelColor(l.Color)
		name := strings.TrimSpace(l.Name)
		if name == "" {
			name = cname
		}
		out.Labels = append(out.Labels, store.ExtLabel{ID: l.ID, Name: name, Color: hex})
	}
	checks := map[string][]trelloChecklist{}
	for _, c := range b.Checklists {
		checks[c.IDCard] = append(checks[c.IDCard], c)
	}
	for _, c := range b.Cards {
		ec := store.ExtCard{ID: c.ID, ListID: c.IDList, Name: c.Name, Pos: float64(c.Pos), Closed: c.Closed, LabelIDs: c.IDLabels}
		if c.Due != nil {
			if t, err := time.Parse(time.RFC3339, *c.Due); err == nil {
				t = t.UTC()
				ec.Due = &t
			}
		}
		ec.Desc, ec.Attachments = describe(c, checks[c.ID])
		out.Cards = append(out.Cards, ec)
	}
	return out
}

// describe junta descrição, checklists e anexos num texto só (o MVP não tem checklists nem armazena arquivos;
// os anexos ficam como links para a origem).
func describe(c trelloCard, lists []trelloChecklist) (string, int) {
	parts := []string{}
	if d := strings.TrimSpace(c.Desc); d != "" {
		parts = append(parts, d)
	}
	sort.SliceStable(lists, func(i, j int) bool { return lists[i].Pos < lists[j].Pos })
	for _, cl := range lists {
		items := cl.CheckItems
		sort.SliceStable(items, func(i, j int) bool { return items[i].Pos < items[j].Pos })
		lines := []string{cl.Name + ":"}
		for _, it := range items {
			mark := "[ ]"
			if it.State == "complete" {
				mark = "[x]"
			}
			lines = append(lines, "- "+mark+" "+it.Name)
		}
		parts = append(parts, strings.Join(lines, "\n"))
	}
	if len(c.Attachments) > 0 {
		lines := []string{"Anexos (Trello):"}
		for _, a := range c.Attachments {
			name := a.Name
			if name == "" {
				name = a.URL
			}
			if a.URL != "" && a.URL != name {
				lines = append(lines, "- "+name+": "+a.URL)
			} else {
				lines = append(lines, "- "+name)
			}
		}
		parts = append(parts, strings.Join(lines, "\n"))
	}
	if c.DueComplete && c.Due != nil {
		parts = append(parts, "Vencimento marcado como concluído no Trello.")
	}
	return strings.Join(parts, "\n\n"), len(c.Attachments)
}

// ---------------------------------------------------------------- API REST

// TrelloClient busca um quadro pela API REST do Trello (chave + token do usuário).
type TrelloClient struct {
	BaseURL string // https://api.trello.com (trocado nos testes)
	HTTP    *http.Client
	Retries int           // tentativas extras em 429/5xx
	Backoff time.Duration // espera inicial (dobra a cada tentativa)
}

func NewTrelloClient(base string) *TrelloClient {
	if base == "" {
		base = "https://api.trello.com"
	}
	return &TrelloClient{BaseURL: strings.TrimRight(base, "/"), HTTP: &http.Client{Timeout: 30 * time.Second}, Retries: 4, Backoff: 500 * time.Millisecond}
}

var shortLink = regexp.MustCompile(`trello\.com/b/([A-Za-z0-9]+)`)

// BoardIDFrom aceita o id/shortLink ou a URL do quadro (https://trello.com/b/AbCd1234/nome).
func BoardIDFrom(s string) string {
	s = strings.TrimSpace(s)
	if m := shortLink.FindStringSubmatch(s); m != nil {
		return m[1]
	}
	return s
}

var validID = regexp.MustCompile(`^[A-Za-z0-9]{6,32}$`)

func (t *TrelloClient) Fetch(ctx context.Context, boardID, key, token string) (*store.ExtBoard, error) {
	boardID = BoardIDFrom(boardID)
	if !validID.MatchString(boardID) {
		return nil, store.Invalid("Informe o id ou a URL do quadro do Trello.")
	}
	if key == "" || token == "" {
		return nil, store.Invalid("Informe a chave (API key) e o token do Trello.")
	}
	var b trelloBoard
	if err := t.get(ctx, "/1/boards/"+boardID, url.Values{"fields": {"name"}, "lists": {"all"}, "labels": {"all"}, "label_fields": {"name,color"}}, key, token, &b); err != nil {
		return nil, err
	}
	// cards: páginas de até 1000, do mais novo para o mais antigo (before = menor id da página anterior)
	seen := map[string]bool{}
	before := ""
	for page := 0; page < 50; page++ {
		q := url.Values{"attachments": {"true"}, "attachment_fields": {"name,url"}, "limit": {"1000"}}
		if before != "" {
			q.Set("before", before)
		}
		var cards []trelloCard
		if err := t.get(ctx, "/1/boards/"+boardID+"/cards/all", q, key, token, &cards); err != nil {
			return nil, err
		}
		for _, c := range cards {
			if !seen[c.ID] {
				seen[c.ID] = true
				b.Cards = append(b.Cards, c)
			}
			if before == "" || c.ID < before {
				before = c.ID
			}
		}
		if len(cards) < 1000 {
			break
		}
	}
	if err := t.get(ctx, "/1/boards/"+boardID+"/checklists", url.Values{"checkItem_fields": {"name,state,pos"}}, key, token, &b.Checklists); err != nil {
		return nil, err
	}
	return convert(&b), nil
}

func (t *TrelloClient) get(ctx context.Context, path string, q url.Values, key, token string, out any) error {
	wait := t.Backoff
	for attempt := 0; ; attempt++ {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, t.BaseURL+path+"?"+q.Encode(), nil)
		if err != nil {
			return err
		}
		// credenciais no header (não vão parar em logs de URL)
		req.Header.Set("Authorization", fmt.Sprintf(`OAuth oauth_consumer_key="%s", oauth_token="%s"`, key, token))
		req.Header.Set("Accept", "application/json")
		resp, err := t.HTTP.Do(req)
		if err != nil {
			if attempt < t.Retries && ctx.Err() == nil {
				if err := sleep(ctx, wait); err != nil {
					return err
				}
				wait *= 2
				continue
			}
			return store.Err(502, "Trello indisponível", "Não foi possível falar com a API do Trello.")
		}
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 50<<20))
		resp.Body.Close()
		switch {
		case resp.StatusCode == 200:
			if err := json.Unmarshal(body, out); err != nil {
				return store.Err(502, "Resposta inesperada do Trello", "")
			}
			return nil
		case resp.StatusCode == 429 || resp.StatusCode >= 500:
			if attempt >= t.Retries {
				return store.Err(502, "Trello indisponível", fmt.Sprintf("A API do Trello respondeu %d repetidamente; tente mais tarde.", resp.StatusCode))
			}
			d := wait
			if s, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && s > 0 {
				d = min(time.Duration(s)*time.Second, 30*time.Second)
			}
			if err := sleep(ctx, d); err != nil {
				return err
			}
			wait *= 2
		case resp.StatusCode == 401:
			return store.Invalid("Chave ou token do Trello inválidos (ou sem acesso a este quadro).")
		case resp.StatusCode == 404 || resp.StatusCode == 400:
			return store.Invalid("Quadro do Trello não encontrado.")
		default:
			return store.Err(502, "Erro do Trello", fmt.Sprintf("A API do Trello respondeu %d.", resp.StatusCode))
		}
	}
}

func sleep(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}
