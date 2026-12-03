package store

import (
	"context"
	"encoding/json"
	"errors"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// ---------------------------------------------------------------- modelo neutro de importação
//
// Cada fonte (Trello agora; Jira depois) converte seus dados para ExtBoard. A aplicação no quadro é
// única para todas as fontes: upsert idempotente por external_refs (reimportar não duplica nada).

type ExtBoard struct {
	Name   string
	Lists  []ExtList
	Cards  []ExtCard
	Labels []ExtLabel
}

type ExtList struct {
	ID     string
	Name   string
	Pos    float64
	Closed bool
}

type ExtLabel struct {
	ID    string
	Name  string
	Color string // #RRGGBB
}

type ExtCard struct {
	ID          string
	ListID      string
	Name        string
	Desc        string
	Pos         float64
	Closed      bool
	Due         *time.Time
	LabelIDs    []string
	Attachments int // anexos referenciados (listados na descrição; o arquivo continua na origem)
}

// ---------------------------------------------------------------- jobs

type ImportStats struct {
	Total       int `json:"total"`       // cards lidos na origem
	Columns     int `json:"columns"`     // colunas criadas
	Cards       int `json:"cards"`       // cards criados
	Updated     int `json:"updated"`     // cards atualizados numa reimportação
	Unchanged   int `json:"unchanged"`   // cards já importados e sem mudança
	Labels      int `json:"labels"`      // etiquetas criadas
	Attachments int `json:"attachments"` // anexos referenciados
	Skipped     int `json:"skipped"`     // arquivados na origem ou excluídos aqui
}

type ImportJob struct {
	ID           string      `json:"id"`
	Provider     string      `json:"provider"`
	Status       string      `json:"status"` // queued | running | completed | failed
	Stats        ImportStats `json:"stats"`
	ErrorSummary *string     `json:"error_summary"`
	CreatedAt    time.Time   `json:"created_at"`
	FinishedAt   *time.Time  `json:"finished_at"`
}

const jobCols = `id::text, provider::text, status::text, stats, error_summary, created_at, finished_at`

func scanJob(r pgx.Row) (ImportJob, error) {
	var j ImportJob
	var raw []byte
	err := r.Scan(&j.ID, &j.Provider, &j.Status, &raw, &j.ErrorSummary, &j.CreatedAt, &j.FinishedAt)
	if err == nil {
		_ = json.Unmarshal(raw, &j.Stats)
	}
	return j, err
}

// CreateImportJob enfileira um job. Só um job ativo por quadro (evita duas importações disputando o mesmo mapeamento).
func (s *Store) CreateImportJob(ctx context.Context, boardID, provider string) (ImportJob, error) {
	var out ImportJob
	err := s.WithTx(ctx, "", func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		var busy bool
		if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM import_jobs WHERE board_id=$1 AND status IN ('queued','running'))`, boardID).Scan(&busy); err != nil {
			return err
		}
		if busy {
			return Err(409, "Importação em andamento", "Aguarde a importação atual terminar.")
		}
		j, err := scanJob(tx.QueryRow(ctx, `INSERT INTO import_jobs(board_id, provider) VALUES($1,$2::provider_type) RETURNING `+jobCols, boardID, provider))
		out = j
		return err
	})
	return out, err
}

func (s *Store) GetImportJob(ctx context.Context, boardID, id string) (ImportJob, error) {
	j, err := scanJob(s.Pool.QueryRow(ctx, `SELECT `+jobCols+` FROM import_jobs WHERE id=$1 AND board_id=$2`, id, boardID))
	if errors.Is(err, pgx.ErrNoRows) {
		return j, Err(404, "Importação não encontrada", "")
	}
	return j, mapErr(err)
}

func (s *Store) ListImportJobs(ctx context.Context, boardID string) ([]ImportJob, error) {
	rows, err := s.Pool.Query(ctx, `SELECT `+jobCols+` FROM import_jobs WHERE board_id=$1 ORDER BY created_at DESC LIMIT 20`, boardID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ImportJob{}
	for rows.Next() {
		j, err := scanJob(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, j)
	}
	return out, rows.Err()
}

func (s *Store) StartImportJob(ctx context.Context, id string) error {
	_, err := s.Pool.Exec(ctx, `UPDATE import_jobs SET status='running' WHERE id=$1`, id)
	return err
}

// FinishImportJob grava o resultado e publica o import.progress final (vira toast nos clientes).
func (s *Store) FinishImportJob(ctx context.Context, boardID, id, actor string, st ImportStats, failure error) error {
	ctx = WithActorType(ctx, "integration")
	status, summary := "completed", ""
	if failure != nil {
		status = "failed"
		var e *Error
		if errors.As(failure, &e) {
			summary = e.Title
			if e.Detail != "" {
				summary = e.Detail
			}
		} else {
			summary = failure.Error()
		}
		if r := []rune(summary); len(r) > 300 {
			summary = string(r[:300])
		}
	}
	raw, _ := json.Marshal(st)
	return s.WithTx(ctx, "", func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		var sum *string
		if summary != "" {
			sum = &summary
		}
		if _, err := tx.Exec(ctx, `UPDATE import_jobs SET status=$2::job_status, stats=$3::jsonb, error_summary=$4, finished_at=now() WHERE id=$1`,
			id, status, string(raw), sum); err != nil {
			return err
		}
		return emit(ctx, tx, boardID, "import.progress", "import_job", &id,
			map[string]any{"job_id": id, "percent": 100, "status": status, "stats": st, "error": summary}, actor, "integration")
	})
}

// FailInterruptedImports encerra jobs que ficaram pela metade num desligamento (chamado na inicialização).
func (s *Store) FailInterruptedImports(ctx context.Context) error {
	_, err := s.Pool.Exec(ctx, `UPDATE import_jobs SET status='failed', finished_at=now(),
		error_summary='Interrompido pelo reinício do servidor; importe de novo (não duplica cards).'
		WHERE status IN ('queued','running')`)
	return err
}

// ---------------------------------------------------------------- aplicação

const importBatch = 25

var hexColor = regexp.MustCompile(`^#[0-9A-Fa-f]{6}$`)

func trunc(s string, n int) string {
	s = strings.TrimSpace(s)
	if r := []rune(s); len(r) > n {
		return strings.TrimSpace(string(r[:n-1])) + "…"
	}
	return s
}

func refLookup(ctx context.Context, tx *Tx, boardID, provider, extType, extID string) (string, bool, error) {
	var id string
	err := tx.QueryRow(ctx, `SELECT internal_id::text FROM external_refs WHERE board_id=$1 AND provider=$2::provider_type AND external_type=$3 AND external_id=$4`,
		boardID, provider, extType, extID).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", false, nil
	}
	return id, err == nil, err
}

func refPut(ctx context.Context, tx *Tx, boardID, provider, extType, extID, intType, intID string) error {
	_, err := tx.Exec(ctx, `INSERT INTO external_refs(board_id, provider, external_type, external_id, internal_type, internal_id, last_synced_at)
		VALUES($1,$2::provider_type,$3,$4,$5,$6,now())
		ON CONFLICT (board_id, provider, external_type, external_id) DO UPDATE SET internal_id=EXCLUDED.internal_id, last_synced_at=now()`,
		boardID, provider, extType, extID, intType, intID)
	return err
}

func setLabels(ctx context.Context, tx *Tx, cardID string, ids []string) error {
	if _, err := tx.Exec(ctx, `DELETE FROM card_labels WHERE card_id=$1`, cardID); err != nil {
		return err
	}
	for _, l := range ids {
		if _, err := tx.Exec(ctx, `INSERT INTO card_labels(card_id, label_id) VALUES($1,$2) ON CONFLICT DO NOTHING`, cardID, l); err != nil {
			return err
		}
	}
	return nil
}

func sameSet(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	m := map[string]int{}
	for _, x := range a {
		m[x]++
	}
	for _, x := range b {
		if m[x] == 0 {
			return false
		}
		m[x]--
	}
	return true
}

func sameDue(a, b *time.Time) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return a.Equal(*b)
}

// ApplyImport aplica os dados externos ao quadro em lotes (uma transação por lote, cada uma com seus
// eventos), para que os clientes vejam os cards chegando e o progresso (import.progress) avançar.
//
// Regras:
//   - lista -> coluna: usa o vínculo de external_refs; sem vínculo, reaproveita coluna de mesmo nome
//     (ex.: "Done"), senão cria; listas arquivadas são ignoradas;
//   - card -> card: com vínculo, atualiza título/descrição/vencimento/etiquetas/coluna só se mudou;
//     sem vínculo, cria no fim da coluna (ordem da origem) com card_key TS-n;
//   - card excluído aqui depois de importado NÃO volta (conta como ignorado);
//   - limites WIP não bloqueiam a importação (é uma carga em lote decidida por quem importa).
func (s *Store) ApplyImport(ctx context.Context, boardID, jobID, provider, actor string, data *ExtBoard) (ImportStats, error) {
	ctx = WithActorType(ctx, "integration")
	st := ImportStats{Total: len(data.Cards)}
	tag := map[string]any{"import_job": jobID}
	with := func(m map[string]any) map[string]any {
		for k, v := range tag {
			m[k] = v
		}
		return m
	}

	lists := append([]ExtList(nil), data.Lists...)
	sort.SliceStable(lists, func(i, j int) bool { return lists[i].Pos < lists[j].Pos })
	listOrder := map[string]int{}
	for i, l := range lists {
		listOrder[l.ID] = i
	}
	colFor := map[string]string{}
	labelFor := map[string]string{}

	// 1) colunas e etiquetas
	err := s.WithTx(ctx, "", func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		existing := map[string]bool{}
		byTitle := map[string]string{}
		var maxPos float64
		rows, err := tx.Query(ctx, `SELECT id::text, title, position::float8 FROM columns WHERE board_id=$1 ORDER BY position`, boardID)
		if err != nil {
			return err
		}
		for rows.Next() {
			var id, title string
			var pos float64
			if err := rows.Scan(&id, &title, &pos); err != nil {
				rows.Close()
				return err
			}
			existing[id] = true
			if _, dup := byTitle[strings.ToLower(title)]; !dup {
				byTitle[strings.ToLower(title)] = id
			}
			if pos > maxPos {
				maxPos = pos
			}
		}
		rows.Close()
		used := map[string]bool{}
		for _, l := range lists {
			if l.Closed {
				continue
			}
			id, ok, err := refLookup(ctx, tx, boardID, provider, "list", l.ID)
			if err != nil {
				return err
			}
			if ok && existing[id] {
				colFor[l.ID], used[id] = id, true
				continue
			}
			title := trunc(l.Name, 80)
			if title == "" {
				title = "Sem nome"
			}
			if id, ok := byTitle[strings.ToLower(title)]; ok && !used[id] {
				colFor[l.ID], used[id] = id, true
			} else {
				maxPos += Step
				if err := tx.QueryRow(ctx, `INSERT INTO columns(board_id,title,position) VALUES($1,$2,$3) RETURNING id::text`, boardID, title, maxPos).Scan(&id); err != nil {
					return err
				}
				col, _ := getColumn(ctx, tx, boardID, id)
				if err := emit(ctx, tx, boardID, "column.created", "column", &id, with(map[string]any{"column": col}), actor, "integration"); err != nil {
					return err
				}
				colFor[l.ID], used[id], existing[id] = id, true, true
				st.Columns++
			}
			if err := refPut(ctx, tx, boardID, provider, "list", l.ID, "column", colFor[l.ID]); err != nil {
				return err
			}
		}
		for _, lb := range data.Labels {
			name := trunc(lb.Name, 60)
			if name == "" {
				name = "Etiqueta"
			}
			color := lb.Color
			if !hexColor.MatchString(color) {
				color = "#B6BBBF"
			}
			var id string
			err := tx.QueryRow(ctx, `SELECT id::text FROM labels WHERE board_id=$1 AND name=$2`, boardID, name).Scan(&id)
			if errors.Is(err, pgx.ErrNoRows) {
				if err := tx.QueryRow(ctx, `INSERT INTO labels(board_id,name,color) VALUES($1,$2,$3) RETURNING id::text`, boardID, name, color).Scan(&id); err != nil {
					return err
				}
				st.Labels++
			} else if err != nil {
				return err
			}
			labelFor[lb.ID] = id
		}
		return emit(ctx, tx, boardID, "import.progress", "import_job", &jobID,
			map[string]any{"job_id": jobID, "percent": 0, "status": "running", "stats": st}, actor, "integration")
	})
	if err != nil {
		return st, err
	}

	// 2) cards, na ordem da origem (lista e depois pos)
	cards := append([]ExtCard(nil), data.Cards...)
	sort.SliceStable(cards, func(i, j int) bool {
		li, lj := listOrder[cards[i].ListID], listOrder[cards[j].ListID]
		if li != lj {
			return li < lj
		}
		return cards[i].Pos < cards[j].Pos
	})
	for start := 0; start < len(cards); start += importBatch {
		if err := ctx.Err(); err != nil {
			return st, err
		}
		end := min(start+importBatch, len(cards))
		err := s.WithTx(ctx, "", func(tx *Tx) error {
			if err := lockBoard(ctx, tx, boardID); err != nil {
				return err
			}
			tail := map[string]float64{}
			nextPos := func(col string) (float64, error) {
				if p, ok := tail[col]; ok {
					tail[col] = p + Step
					return p + Step, nil
				}
				var p float64
				if err := tx.QueryRow(ctx, `SELECT COALESCE(MAX(position),0)::float8 FROM cards WHERE column_id=$1 AND deleted_at IS NULL`, col).Scan(&p); err != nil {
					return 0, err
				}
				tail[col] = p + Step
				return p + Step, nil
			}
			for _, ec := range cards[start:end] {
				col := colFor[ec.ListID]
				if ec.Closed || col == "" {
					st.Skipped++
					continue
				}
				labels := []string{}
				for _, l := range ec.LabelIDs {
					if id, ok := labelFor[l]; ok {
						labels = append(labels, id)
					}
				}
				title := trunc(ec.Name, 200)
				if title == "" {
					title = "Sem título"
				}
				var desc *string
				if d := strings.TrimSpace(ec.Desc); d != "" {
					desc = &d
				}
				cardID, linked, err := refLookup(ctx, tx, boardID, provider, "card", ec.ID)
				if err != nil {
					return err
				}
				if linked {
					var gone bool
					if err := tx.QueryRow(ctx, `SELECT NOT EXISTS(SELECT 1 FROM cards WHERE id=$1 AND board_id=$2 AND deleted_at IS NULL)`, cardID, boardID).Scan(&gone); err != nil {
						return err
					}
					if gone { // excluído aqui: respeita a decisão local
						st.Skipped++
						continue
					}
					cur, err := getCard(ctx, tx, boardID, cardID, true)
					if err != nil {
						return err
					}
					curDesc := ""
					if cur.Description != nil {
						curDesc = *cur.Description
					}
					newDesc := ""
					if desc != nil {
						newDesc = *desc
					}
					moved := cur.ColumnID != col
					if cur.Title == title && curDesc == newDesc && sameDue(cur.DueAt, ec.Due) && sameSet(cur.LabelIDs, labels) && !moved {
						st.Unchanged++
						st.Attachments += ec.Attachments
						continue
					}
					pos := cur.Position
					if moved {
						if pos, err = nextPos(col); err != nil {
							return err
						}
					}
					if _, err := tx.Exec(ctx, `UPDATE cards SET title=$2, description=$3, due_at=$4, column_id=$5, position=$6, version=version+1, updated_at=now() WHERE id=$1`,
						cardID, title, desc, ec.Due, col, pos); err != nil {
						return err
					}
					if err := setLabels(ctx, tx, cardID, labels); err != nil {
						return err
					}
					out, err := getCard(ctx, tx, boardID, cardID, false)
					if err != nil {
						return err
					}
					etype, payload := "card.updated", map[string]any{"card": out}
					if moved {
						c, _ := getColumn(ctx, tx, boardID, col)
						etype, payload = "card.moved", map[string]any{"card": out, "from_column_id": cur.ColumnID, "to_column_title": c.Title}
					}
					if err := emit(ctx, tx, boardID, etype, "card", &cardID, with(payload), actor, "integration"); err != nil {
						return err
					}
					st.Updated++
					st.Attachments += ec.Attachments
					continue
				}
				pos, err := nextPos(col)
				if err != nil {
					return err
				}
				if err := tx.QueryRow(ctx, `INSERT INTO cards(board_id,column_id,card_key,title,description,position,due_at)
					VALUES($1,$2,'TS-'||((SELECT COUNT(*) FROM cards WHERE board_id=$1)+1),$3,$4,$5,$6) RETURNING id::text`,
					boardID, col, title, desc, pos, ec.Due).Scan(&cardID); err != nil {
					return err
				}
				if err := setLabels(ctx, tx, cardID, labels); err != nil {
					return err
				}
				if err := refPut(ctx, tx, boardID, provider, "card", ec.ID, "card", cardID); err != nil {
					return err
				}
				out, err := getCard(ctx, tx, boardID, cardID, false)
				if err != nil {
					return err
				}
				if err := emit(ctx, tx, boardID, "card.created", "card", &cardID, with(map[string]any{"card": out}), actor, "integration"); err != nil {
					return err
				}
				st.Cards++
				st.Attachments += ec.Attachments
			}
			pct := 100 * end / len(cards)
			if end < len(cards) && pct >= 100 {
				pct = 99
			}
			return emit(ctx, tx, boardID, "import.progress", "import_job", &jobID,
				map[string]any{"job_id": jobID, "percent": pct, "status": "running", "stats": st}, actor, "integration")
		})
		if err != nil {
			return st, err
		}
	}
	return st, nil
}
