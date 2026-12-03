// tscli - CLI mínima do TaskStream (RF11, ponto de extensão do Item 5).
//
// Usa um token de CLI gerado pelo administrador do quadro (Integrações > CLI no app, ou
// POST /api/v1/boards/{id}/cli-tokens). As ações aparecem no quadro como "CLI · <nome do token>".
//
//	set TASKSTREAM_API=http://localhost:8086
//	set TASKSTREAM_TOKEN=<token da CLI>
//	go run ./cmd/tscli show
//	go run ./cmd/tscli add "Corrigir login" "In Progress"
//	go run ./cmd/tscli move TS-3 Done
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

type column struct {
	ID       string  `json:"id"`
	Title    string  `json:"title"`
	Position float64 `json:"position"`
}

type card struct {
	ID       string  `json:"id"`
	ColumnID string  `json:"column_id"`
	CardKey  string  `json:"card_key"`
	Title    string  `json:"title"`
	Position float64 `json:"position"`
	Version  int     `json:"version"`
}

type session struct {
	BoardID  string `json:"board_id"`
	Snapshot struct {
		Board   struct{ Title string } `json:"board"`
		Columns []column               `json:"columns"`
		Cards   []card                 `json:"cards"`
	} `json:"snapshot"`
}

var (
	api    = strings.TrimRight(envOr("TASKSTREAM_API", "http://localhost:8086"), "/")
	token  = os.Getenv("TASKSTREAM_TOKEN")
	client = &http.Client{Timeout: 15 * time.Second}
)

func envOr(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func main() {
	if token == "" || len(os.Args) < 2 {
		usage()
	}
	var err error
	switch os.Args[1] {
	case "show":
		err = show()
	case "add":
		if len(os.Args) < 3 {
			usage()
		}
		col := ""
		if len(os.Args) > 3 {
			col = os.Args[3]
		}
		err = add(os.Args[2], col)
	case "move":
		if len(os.Args) < 4 {
			usage()
		}
		err = move(os.Args[2], os.Args[3])
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "erro:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, `uso (defina TASKSTREAM_TOKEN e, se preciso, TASKSTREAM_API):
  tscli show                       lista colunas e cards
  tscli add "<título>" [coluna]    cria card (padrão: primeira coluna)
  tscli move <TS-n> <coluna>       move card para o fim da coluna`)
	os.Exit(2)
}

func call(method, path string, body any, out any) error {
	var rd io.Reader
	if body != nil {
		raw, _ := json.Marshal(body)
		rd = bytes.NewReader(raw)
	}
	req, _ := http.NewRequest(method, api+"/api/v1"+path, rd)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Board-Token", token)
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("API indisponível em %s: %w", api, err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 400 {
		var p struct{ Detail string }
		_ = json.Unmarshal(raw, &p)
		if p.Detail == "" {
			p.Detail = resp.Status
		}
		return fmt.Errorf("%s", p.Detail)
	}
	if out != nil {
		return json.Unmarshal(raw, out)
	}
	return nil
}

func load() (*session, error) {
	var s session
	if err := call("GET", "/session", nil, &s); err != nil {
		return nil, err
	}
	sort.Slice(s.Snapshot.Columns, func(i, j int) bool { return s.Snapshot.Columns[i].Position < s.Snapshot.Columns[j].Position })
	sort.Slice(s.Snapshot.Cards, func(i, j int) bool { return s.Snapshot.Cards[i].Position < s.Snapshot.Cards[j].Position })
	return &s, nil
}

func findColumn(s *session, name string) (column, error) {
	for _, c := range s.Snapshot.Columns {
		if strings.EqualFold(c.Title, name) {
			return c, nil
		}
	}
	names := []string{}
	for _, c := range s.Snapshot.Columns {
		names = append(names, c.Title)
	}
	return column{}, fmt.Errorf("coluna %q não existe (colunas: %s)", name, strings.Join(names, ", "))
}

func show() error {
	s, err := load()
	if err != nil {
		return err
	}
	fmt.Printf("%s\n", s.Snapshot.Board.Title)
	for _, col := range s.Snapshot.Columns {
		fmt.Printf("\n== %s\n", col.Title)
		for _, c := range s.Snapshot.Cards {
			if c.ColumnID == col.ID {
				fmt.Printf("  %-6s %s\n", c.CardKey, c.Title)
			}
		}
	}
	return nil
}

func add(title, colName string) error {
	s, err := load()
	if err != nil {
		return err
	}
	if len(s.Snapshot.Columns) == 0 {
		return fmt.Errorf("o quadro não tem colunas")
	}
	col := s.Snapshot.Columns[0]
	if colName != "" {
		if col, err = findColumn(s, colName); err != nil {
			return err
		}
	}
	var c card
	if err := call("POST", "/boards/"+s.BoardID+"/cards", map[string]any{"column_id": col.ID, "title": title}, &c); err != nil {
		return err
	}
	fmt.Printf("criado %s em %s\n", c.CardKey, col.Title)
	return nil
}

func move(key, colName string) error {
	s, err := load()
	if err != nil {
		return err
	}
	col, err := findColumn(s, colName)
	if err != nil {
		return err
	}
	var target *card
	last := 0.0
	for i, c := range s.Snapshot.Cards {
		if strings.EqualFold(c.CardKey, key) {
			target = &s.Snapshot.Cards[i]
		}
		if c.ColumnID == col.ID && c.Position > last {
			last = c.Position
		}
	}
	if target == nil {
		return fmt.Errorf("card %s não encontrado", key)
	}
	body := map[string]any{"column_id": col.ID, "position": last + 1024, "version": target.Version}
	if err := call("POST", "/boards/"+s.BoardID+"/cards/"+target.ID+"/move", body, nil); err != nil {
		return err
	}
	fmt.Printf("%s -> %s\n", target.CardKey, col.Title)
	return nil
}
