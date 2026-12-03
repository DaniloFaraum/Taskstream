// Package store implementa as regras do Kanban sobre PostgreSQL (schema.sql da Entrega 1).
// Item 4: links de compartilhamento (links.go).
// Item 5: importação (imports.go), tokens de CLI (cli.go) e automação GitHub (automation.go).
//
// Princípios aplicados:
//   - tokens só existem como SHA-256 (hex) no banco;
//   - colunas e cards usam position fracionária (numeric) para reordenar sem reescrever a coluna;
//   - version em boards/columns/cards: controle otimista (409);
//   - toda alteração grava o evento em board_events NA MESMA transação, com seq por quadro;
//   - exclusão lógica de cards (deleted_at).
package store

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

const Step = 1024.0

var defaultColumns = []string{"Backlog", "To do", "In Progress", "Done"}

// ---------------------------------------------------------------- erros (RFC 7807)

type Error struct {
	Status int
	Title  string
	Detail string
	Kind   string
}

func (e *Error) Error() string { return e.Title }

func Err(status int, title, detail string) *Error {
	return &Error{Status: status, Title: title, Detail: detail, Kind: "about:blank"}
}

func Invalid(detail string) *Error { return Err(422, "Dados inválidos", detail) }

func Conflict(what string) *Error {
	return &Error{Status: 409, Title: "Conflito de versão",
		Detail: what + " foi alterado por outra pessoa; recarregue.",
		Kind:   "https://taskstream.com/problems/version-conflict"}
}

func mapErr(err error) error {
	var e *Error
	if errors.As(err, &e) {
		return err
	}
	if errors.Is(err, pgx.ErrNoRows) {
		return Err(404, "Recurso não encontrado", "")
	}
	var pg *pgconn.PgError
	if errors.As(err, &pg) {
		switch pg.Code {
		case "22P02": // uuid malformado na URL ou no corpo
			return Err(404, "Recurso não encontrado", "")
		case "23505":
			return Invalid("Registro duplicado (ex.: posição já ocupada).")
		case "23514", "23503":
			return Invalid("Valor fora das regras do modelo.")
		}
	}
	return err
}

// ---------------------------------------------------------------- modelos

type Board struct {
	ID          string    `json:"id"`
	Title       string    `json:"title"`
	IsEncrypted bool      `json:"is_encrypted"`
	KdfParams   any       `json:"kdf_params"`
	Version     int       `json:"version"`
	CreatedAt   time.Time `json:"created_at"`
	UpdatedAt   time.Time `json:"updated_at"`
}

type Column struct {
	ID       string  `json:"id"`
	Title    string  `json:"title"`
	Position float64 `json:"position"`
	WipLimit *int    `json:"wip_limit"`
	Version  int     `json:"version"`
}

type Card struct {
	ID          string     `json:"id"`
	ColumnID    string     `json:"column_id"`
	CardKey     *string    `json:"card_key"`
	Title       string     `json:"title"`
	Description *string    `json:"description"`
	Position    float64    `json:"position"`
	DueAt       *time.Time `json:"due_at"`
	Version     int        `json:"version"`
	LabelIDs    []string   `json:"label_ids"`
	CreatedAt   time.Time  `json:"created_at"`
	UpdatedAt   time.Time  `json:"updated_at"`
}

type Label struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Color string `json:"color"`
}

type Snapshot struct {
	Board   Board    `json:"board"`
	Columns []Column `json:"columns"`
	Cards   []Card   `json:"cards"`
	Labels  []Label  `json:"labels"`
}

type Event struct {
	Seq    int64          `json:"seq"`
	Type   string         `json:"type"`
	Actor  EventActor     `json:"actor"`
	Entity EventEntity    `json:"entity"`
	Data   map[string]any `json:"data"`
	At     time.Time      `json:"at"`
}
type EventActor struct {
	Type  string `json:"type"`
	Label string `json:"label"`
}
type EventEntity struct {
	Type string  `json:"type"`
	ID   *string `json:"id"`
}

// ---------------------------------------------------------------- store e transações

type Store struct {
	Pool *pgxpool.Pool
	// OnCommit é chamado DEPOIS do commit, uma vez por quadro alterado (usado pelo tempo real).
	OnCommit func(boardID string)
	// OnRevoke é chamado depois que um link é revogado (o Hub derruba as conexões dele).
	OnRevoke func(boardID, linkID string)
}

func New(ctx context.Context, dsn string) (*Store, error) {
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		return nil, err
	}
	if err := pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, err
	}
	return &Store{Pool: pool}, nil
}

// Migrate cria o que o schema.sql da Entrega 1 não traz (chaves de idempotência).
func (s *Store) Migrate(ctx context.Context) error {
	_, err := s.Pool.Exec(ctx, `CREATE TABLE IF NOT EXISTS idempotency_keys(
		key text NOT NULL, route text NOT NULL, status integer NOT NULL, body jsonb NOT NULL,
		created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (key, route))`)
	return err
}

type Tx struct {
	pgx.Tx
	dirty  map[string]struct{}
	Origin string // client id de quem originou a alteração (suprime o toast do próprio autor)
}

func (s *Store) WithTx(ctx context.Context, origin string, fn func(*Tx) error) error {
	t, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	tx := &Tx{Tx: t, dirty: map[string]struct{}{}, Origin: origin}
	if err := fn(tx); err != nil {
		_ = t.Rollback(ctx)
		return mapErr(err)
	}
	if err := t.Commit(ctx); err != nil {
		return mapErr(err)
	}
	if s.OnCommit != nil {
		for b := range tx.dirty {
			s.OnCommit(b)
		}
	}
	return nil
}

// querier é satisfeito por pgx.Tx e por *pgxpool.Pool.
type querier interface {
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
}

// lockBoard serializa as escritas de um mesmo quadro (garante seq sem lacunas nem duplicatas).
func lockBoard(ctx context.Context, tx *Tx, boardID string) error {
	var x int
	return tx.QueryRow(ctx, `SELECT 1 FROM boards WHERE id=$1 FOR UPDATE`, boardID).Scan(&x)
}

type actorKey struct{}

// WithActorType marca as alterações feitas com este contexto (ex.: "cli"); padrão = "user".
func WithActorType(ctx context.Context, t string) context.Context {
	return context.WithValue(ctx, actorKey{}, t)
}

func emit(ctx context.Context, tx *Tx, boardID, etype, entityType string, entityID *string, payload map[string]any, actor, actorType string) error {
	if t, ok := ctx.Value(actorKey{}).(string); ok && t != "" && actorType == "user" {
		actorType = t
	}
	if payload == nil {
		payload = map[string]any{}
	}
	if tx.Origin != "" {
		payload["origin"] = tx.Origin
	}
	raw, _ := json.Marshal(payload)
	_, err := tx.Exec(ctx, `INSERT INTO board_events(board_id, seq, actor_type, actor_label, event_type, entity_type, entity_id, payload)
		VALUES($1, (SELECT COALESCE(MAX(seq),0)+1 FROM board_events WHERE board_id=$1), $2::actor_type, $3, $4, $5, $6, $7::jsonb)`,
		boardID, actorType, actor, etype, entityType, entityID, string(raw))
	if err != nil {
		return err
	}
	tx.dirty[boardID] = struct{}{}
	return nil
}

// ---------------------------------------------------------------- tokens

const b62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

// NewToken gera 22 caracteres base62 (~131 bits) com crypto/rand.
func NewToken() string {
	out := make([]byte, 22)
	max := big.NewInt(int64(len(b62)))
	for i := range out {
		n, err := rand.Int(rand.Reader, max)
		if err != nil {
			panic(err)
		}
		out[i] = b62[n.Int64()]
	}
	return string(out)
}

func Hash(t string) string {
	h := sha256.Sum256([]byte(t))
	return hex.EncodeToString(h[:])
}

// ---------------------------------------------------------------- leitura

func scanBoard(r pgx.Row) (Board, error) {
	var b Board
	err := r.Scan(&b.ID, &b.Title, &b.IsEncrypted, &b.Version, &b.CreatedAt, &b.UpdatedAt)
	return b, err
}

const boardCols = `id::text, title, is_encrypted, version, created_at, updated_at`
const columnCols = `id::text, title, position::float8, wip_limit, version`
const cardCols = `id::text, column_id::text, card_key, title, description, position::float8, due_at, version, created_at, updated_at`

func scanColumn(r pgx.Row) (Column, error) {
	var c Column
	err := r.Scan(&c.ID, &c.Title, &c.Position, &c.WipLimit, &c.Version)
	return c, err
}

func scanCard(r pgx.Row) (Card, error) {
	var c Card
	err := r.Scan(&c.ID, &c.ColumnID, &c.CardKey, &c.Title, &c.Description, &c.Position, &c.DueAt, &c.Version, &c.CreatedAt, &c.UpdatedAt)
	c.LabelIDs = []string{}
	return c, err
}

func getBoard(ctx context.Context, q querier, id string) (Board, error) {
	b, err := scanBoard(q.QueryRow(ctx, `SELECT `+boardCols+` FROM boards WHERE id=$1`, id))
	return b, mapErr(err)
}

func getColumn(ctx context.Context, q querier, boardID, id string) (Column, error) {
	c, err := scanColumn(q.QueryRow(ctx, `SELECT `+columnCols+` FROM columns WHERE id=$1 AND board_id=$2`, id, boardID))
	if errors.Is(err, pgx.ErrNoRows) {
		return c, Err(404, "Coluna não encontrada", "")
	}
	return c, mapErr(err)
}

func getCard(ctx context.Context, q querier, boardID, id string, forUpdate bool) (Card, error) {
	sql := `SELECT ` + cardCols + ` FROM cards WHERE id=$1 AND board_id=$2 AND deleted_at IS NULL`
	if forUpdate {
		sql += ` FOR UPDATE`
	}
	c, err := scanCard(q.QueryRow(ctx, sql, id, boardID))
	if errors.Is(err, pgx.ErrNoRows) {
		return c, Err(404, "Card não encontrado", "")
	}
	if err != nil {
		return c, mapErr(err)
	}
	rows, err := q.Query(ctx, `SELECT label_id::text FROM card_labels WHERE card_id=$1 ORDER BY label_id`, id)
	if err != nil {
		return c, err
	}
	defer rows.Close()
	for rows.Next() {
		var l string
		if err := rows.Scan(&l); err != nil {
			return c, err
		}
		c.LabelIDs = append(c.LabelIDs, l)
	}
	return c, rows.Err()
}

func (s *Store) Snapshot(ctx context.Context, boardID string) (Snapshot, error) {
	return snapshot(ctx, s.Pool, boardID)
}

func snapshot(ctx context.Context, q querier, boardID string) (Snapshot, error) {
	snap := Snapshot{Columns: []Column{}, Cards: []Card{}, Labels: []Label{}}
	b, err := getBoard(ctx, q, boardID)
	if err != nil {
		return snap, err
	}
	snap.Board = b
	rows, err := q.Query(ctx, `SELECT `+columnCols+` FROM columns WHERE board_id=$1 ORDER BY position`, boardID)
	if err != nil {
		return snap, err
	}
	for rows.Next() {
		c, err := scanColumn(rows)
		if err != nil {
			rows.Close()
			return snap, err
		}
		snap.Columns = append(snap.Columns, c)
	}
	rows.Close()
	rows, err = q.Query(ctx, `SELECT `+cardCols+` FROM cards WHERE board_id=$1 AND deleted_at IS NULL ORDER BY position`, boardID)
	if err != nil {
		return snap, err
	}
	for rows.Next() {
		c, err := scanCard(rows)
		if err != nil {
			rows.Close()
			return snap, err
		}
		snap.Cards = append(snap.Cards, c)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return snap, err
	}
	// etiquetas (Item 5: chegam pela importação do Trello)
	rows, err = q.Query(ctx, `SELECT id::text, name, color FROM labels WHERE board_id=$1 ORDER BY name`, boardID)
	if err != nil {
		return snap, err
	}
	for rows.Next() {
		var l Label
		if err := rows.Scan(&l.ID, &l.Name, &l.Color); err != nil {
			rows.Close()
			return snap, err
		}
		snap.Labels = append(snap.Labels, l)
	}
	rows.Close()
	if len(snap.Labels) == 0 {
		return snap, rows.Err()
	}
	idx := map[string]int{}
	for i, c := range snap.Cards {
		idx[c.ID] = i
	}
	rows, err = q.Query(ctx, `SELECT cl.card_id::text, cl.label_id::text FROM card_labels cl JOIN cards c ON c.id=cl.card_id
		WHERE c.board_id=$1 AND c.deleted_at IS NULL ORDER BY cl.label_id`, boardID)
	if err != nil {
		return snap, err
	}
	defer rows.Close()
	for rows.Next() {
		var cid, lid string
		if err := rows.Scan(&cid, &lid); err != nil {
			return snap, err
		}
		if i, ok := idx[cid]; ok {
			snap.Cards[i].LabelIDs = append(snap.Cards[i].LabelIDs, lid)
		}
	}
	return snap, rows.Err()
}

func (s *Store) CurrentSeq(ctx context.Context, boardID string) (int64, error) {
	var n int64
	err := s.Pool.QueryRow(ctx, `SELECT COALESCE(MAX(seq),0) FROM board_events WHERE board_id=$1`, boardID).Scan(&n)
	return n, err
}

func (s *Store) EventsAfter(ctx context.Context, boardID string, lastSeq int64) ([]Event, error) {
	rows, err := s.Pool.Query(ctx, `SELECT seq, event_type, actor_type::text, actor_label, entity_type, entity_id::text, payload, created_at
		FROM board_events WHERE board_id=$1 AND seq>$2 ORDER BY seq LIMIT 1000`, boardID, lastSeq)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Event{}
	for rows.Next() {
		var e Event
		var raw []byte
		if err := rows.Scan(&e.Seq, &e.Type, &e.Actor.Type, &e.Actor.Label, &e.Entity.Type, &e.Entity.ID, &raw, &e.At); err != nil {
			return nil, err
		}
		_ = json.Unmarshal(raw, &e.Data)
		out = append(out, e)
	}
	return out, rows.Err()
}

// ---------------------------------------------------------------- acesso

// Resolved descreve o portador de um token.
type Resolved struct {
	BoardID string
	Role    string // "editor" | "viewer"
	LinkID  string // vazio para o link principal
	Kind    string // "" (link) | "cli" (Item 5)
	Name    string // nome do token de CLI
}

func (s *Store) CheckAdmin(ctx context.Context, boardID, adminToken string) bool {
	if adminToken == "" {
		return false
	}
	var ok bool
	err := s.Pool.QueryRow(ctx, `SELECT admin_hash=$2 FROM boards WHERE id=$1`, boardID, Hash(adminToken)).Scan(&ok)
	return err == nil && ok
}

func (s *Store) ResolveToken(ctx context.Context, token string) (Resolved, error) {
	if token == "" {
		return Resolved{}, Err(401, "Token ausente", "Envie o header X-Board-Token.")
	}
	var id string
	err := s.Pool.QueryRow(ctx, `SELECT id::text FROM boards WHERE token_hash=$1`, Hash(token)).Scan(&id)
	if err == nil {
		return Resolved{BoardID: id, Role: "editor"}, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return Resolved{}, err
	}
	r, err := s.resolveLink(ctx, token)
	if err == nil {
		return r, nil
	}
	if cli, cerr := s.resolveCLI(ctx, token); cerr == nil {
		return cli, nil
	}
	return r, err
}

// ---------------------------------------------------------------- validação

func cleanTitle(v any, max int, field string) (string, error) {
	s, ok := v.(string)
	if !ok || strings.TrimSpace(s) == "" {
		return "", Invalid(fmt.Sprintf("'%s' é obrigatório.", field))
	}
	s = strings.TrimSpace(s)
	if utf8.RuneCountInString(s) > max {
		return "", Invalid(fmt.Sprintf("'%s' excede %d caracteres.", field, max))
	}
	return s, nil
}

func asPosition(v any) (float64, error) {
	f, ok := v.(float64)
	if !ok {
		return 0, Invalid("'position' deve ser numérico.")
	}
	return f, nil
}

func asWip(v any) (*int, error) {
	if v == nil {
		return nil, nil
	}
	f, ok := v.(float64)
	if !ok || f < 1 || f != float64(int(f)) {
		return nil, Invalid("'wip_limit' deve ser inteiro >= 1 ou null.")
	}
	n := int(f)
	return &n, nil
}

func asDue(v any) (*time.Time, error) {
	if v == nil {
		return nil, nil
	}
	s, ok := v.(string)
	if ok {
		if t, err := time.Parse(time.RFC3339, s); err == nil {
			return &t, nil
		}
	}
	return nil, Invalid("'due_at' deve ser data ISO 8601.")
}

func asDesc(v any) (*string, error) {
	if v == nil {
		return nil, nil
	}
	s, ok := v.(string)
	if !ok {
		return nil, Invalid("'description' deve ser texto.")
	}
	return &s, nil
}

// CheckVersion compara If-Match (ex.: "3") com a versão atual. ifMatch vazio = não confere.
func checkVersion(current int, ifMatch, what string) error {
	if ifMatch == "" {
		return nil
	}
	want, err := strconv.Atoi(strings.Trim(strings.TrimSpace(ifMatch), `"`))
	if err != nil {
		return Invalid("If-Match deve ser um número de versão.")
	}
	if want != current {
		return Conflict(what)
	}
	return nil
}

// ---------------------------------------------------------------- quadros

type Created struct {
	Board      Board
	Token      string
	AdminToken string
}

func (s *Store) CreateBoard(ctx context.Context, origin string, rawTitle any) (Created, error) {
	title, err := cleanTitle(rawTitle, 120, "title")
	if err != nil {
		return Created{}, err
	}
	token, admin := NewToken(), NewToken()
	var out Created
	err = s.WithTx(ctx, origin, func(tx *Tx) error {
		var id string
		if err := tx.QueryRow(ctx, `INSERT INTO boards(token_hash, admin_hash, title) VALUES($1,$2,$3) RETURNING id::text`,
			Hash(token), Hash(admin), title).Scan(&id); err != nil {
			return err
		}
		for i, name := range defaultColumns {
			if _, err := tx.Exec(ctx, `INSERT INTO columns(board_id, title, position) VALUES($1,$2,$3)`, id, name, float64(i+1)*Step); err != nil {
				return err
			}
		}
		if err := emit(ctx, tx, id, "board.created", "board", &id, map[string]any{"title": title}, "Sistema", "system"); err != nil {
			return err
		}
		b, err := getBoard(ctx, tx, id)
		out = Created{Board: b, Token: token, AdminToken: admin}
		return err
	})
	return out, err
}

func (s *Store) PatchBoard(ctx context.Context, origin, boardID, ifMatch, actor string, body map[string]any) (Board, error) {
	var out Board
	err := s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		cur, err := getBoard(ctx, tx, boardID)
		if err != nil {
			return err
		}
		if err := checkVersion(cur.Version, ifMatch, "O quadro"); err != nil {
			return err
		}
		title, err := cleanTitle(body["title"], 120, "title")
		if err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE boards SET title=$2, version=version+1, updated_at=now() WHERE id=$1`, boardID, title); err != nil {
			return err
		}
		out, _ = getBoard(ctx, tx, boardID)
		return emit(ctx, tx, boardID, "board.updated", "board", &boardID, map[string]any{"board": out}, actor, "user")
	})
	return out, err
}

// ---------------------------------------------------------------- colunas

func activeCount(ctx context.Context, q querier, columnID string) (int, error) {
	var n int
	err := q.QueryRow(ctx, `SELECT COUNT(*) FROM cards WHERE column_id=$1 AND deleted_at IS NULL`, columnID).Scan(&n)
	return n, err
}

func checkWip(ctx context.Context, q querier, col Column) error {
	if col.WipLimit == nil {
		return nil
	}
	n, err := activeCount(ctx, q, col.ID)
	if err != nil {
		return err
	}
	if n+1 > *col.WipLimit {
		return Invalid(fmt.Sprintf("Limite WIP atingido: a coluna '%s' permite no máximo %d cards.", col.Title, *col.WipLimit))
	}
	return nil
}

func (s *Store) CreateColumn(ctx context.Context, origin, boardID, actor string, body map[string]any) (Column, error) {
	var out Column
	err := s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		title, err := cleanTitle(body["title"], 80, "title")
		if err != nil {
			return err
		}
		wip, err := asWip(body["wip_limit"])
		if err != nil {
			return err
		}
		var pos float64
		if v, ok := body["position"]; ok && v != nil {
			if pos, err = asPosition(v); err != nil {
				return err
			}
		} else if err := tx.QueryRow(ctx, `SELECT COALESCE(MAX(position),0)::float8+$2 FROM columns WHERE board_id=$1`, boardID, Step).Scan(&pos); err != nil {
			return err
		}
		var id string
		if err := tx.QueryRow(ctx, `INSERT INTO columns(board_id,title,position,wip_limit) VALUES($1,$2,$3,$4) RETURNING id::text`,
			boardID, title, pos, wip).Scan(&id); err != nil {
			return err
		}
		out, _ = getColumn(ctx, tx, boardID, id)
		return emit(ctx, tx, boardID, "column.created", "column", &id, map[string]any{"column": out}, actor, "user")
	})
	return out, err
}

func (s *Store) PatchColumn(ctx context.Context, origin, boardID, columnID, ifMatch, actor string, body map[string]any) (Column, error) {
	var out Column
	err := s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		cur, err := getColumn(ctx, tx, boardID, columnID)
		if err != nil {
			return err
		}
		if err := checkVersion(cur.Version, ifMatch, "A coluna"); err != nil {
			return err
		}
		title, pos, wip := cur.Title, cur.Position, cur.WipLimit
		if v, ok := body["title"]; ok {
			if title, err = cleanTitle(v, 80, "title"); err != nil {
				return err
			}
		}
		if v, ok := body["position"]; ok {
			if pos, err = asPosition(v); err != nil {
				return err
			}
		}
		if v, ok := body["wip_limit"]; ok {
			if wip, err = asWip(v); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, `UPDATE columns SET title=$2, position=$3, wip_limit=$4, version=version+1, updated_at=now() WHERE id=$1`,
			columnID, title, pos, wip); err != nil {
			return err
		}
		out, _ = getColumn(ctx, tx, boardID, columnID)
		return emit(ctx, tx, boardID, "column.updated", "column", &columnID, map[string]any{"column": out}, actor, "user")
	})
	return out, err
}

func (s *Store) DeleteColumn(ctx context.Context, origin, boardID, columnID, actor string) error {
	return s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		if _, err := getColumn(ctx, tx, boardID, columnID); err != nil {
			return err
		}
		n, err := activeCount(ctx, tx, columnID)
		if err != nil {
			return err
		}
		if n > 0 {
			return Err(422, "Coluna não está vazia", fmt.Sprintf("Mova ou exclua os %d card(s) antes de remover a coluna.", n))
		}
		if _, err := tx.Exec(ctx, `DELETE FROM cards WHERE column_id=$1`, columnID); err != nil { // só restam excluídos logicamente
			return err
		}
		if _, err := tx.Exec(ctx, `DELETE FROM columns WHERE id=$1`, columnID); err != nil {
			return err
		}
		return emit(ctx, tx, boardID, "column.deleted", "column", &columnID, map[string]any{"id": columnID}, actor, "user")
	})
}

// ---------------------------------------------------------------- cards

func (s *Store) CreateCard(ctx context.Context, origin, boardID, actor string, body map[string]any) (Card, error) {
	var out Card
	err := s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		title, err := cleanTitle(body["title"], 200, "title")
		if err != nil {
			return err
		}
		colID, _ := body["column_id"].(string)
		col, err := getColumn(ctx, tx, boardID, colID)
		if err != nil {
			return err
		}
		if err := checkWip(ctx, tx, col); err != nil {
			return err
		}
		desc, err := asDesc(body["description"])
		if err != nil {
			return err
		}
		due, err := asDue(body["due_at"])
		if err != nil {
			return err
		}
		var pos float64
		if err := tx.QueryRow(ctx, `SELECT COALESCE(MAX(position),0)::float8+$2 FROM cards WHERE column_id=$1 AND deleted_at IS NULL`, colID, Step).Scan(&pos); err != nil {
			return err
		}
		var id string
		// card_key sequencial por quadro (TS-1, TS-2...); seguro porque o quadro está travado.
		if err := tx.QueryRow(ctx, `INSERT INTO cards(board_id,column_id,card_key,title,description,position,due_at)
			VALUES($1,$2,'TS-'||((SELECT COUNT(*) FROM cards WHERE board_id=$1)+1),$3,$4,$5,$6) RETURNING id::text`,
			boardID, colID, title, desc, pos, due).Scan(&id); err != nil {
			return err
		}
		out, _ = getCard(ctx, tx, boardID, id, false)
		return emit(ctx, tx, boardID, "card.created", "card", &id, map[string]any{"card": out}, actor, "user")
	})
	return out, err
}

func (s *Store) PatchCard(ctx context.Context, origin, boardID, cardID, ifMatch, actor string, body map[string]any) (Card, error) {
	var out Card
	err := s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		cur, err := getCard(ctx, tx, boardID, cardID, true)
		if err != nil {
			return err
		}
		if err := checkVersion(cur.Version, ifMatch, "O card"); err != nil {
			return err
		}
		title, desc, due := cur.Title, cur.Description, cur.DueAt
		if v, ok := body["title"]; ok {
			if title, err = cleanTitle(v, 200, "title"); err != nil {
				return err
			}
		}
		if v, ok := body["description"]; ok {
			if desc, err = asDesc(v); err != nil {
				return err
			}
		}
		if v, ok := body["due_at"]; ok {
			if due, err = asDue(v); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, `UPDATE cards SET title=$2, description=$3, due_at=$4, version=version+1, updated_at=now() WHERE id=$1`,
			cardID, title, desc, due); err != nil {
			return err
		}
		out, _ = getCard(ctx, tx, boardID, cardID, false)
		return emit(ctx, tx, boardID, "card.updated", "card", &cardID, map[string]any{"card": out}, actor, "user")
	})
	return out, err
}

func (s *Store) DeleteCard(ctx context.Context, origin, boardID, cardID, actor string) error {
	return s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		if _, err := getCard(ctx, tx, boardID, cardID, true); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE cards SET deleted_at=now(), version=version+1 WHERE id=$1`, cardID); err != nil {
			return err
		}
		return emit(ctx, tx, boardID, "card.deleted", "card", &cardID, map[string]any{"id": cardID}, actor, "user")
	})
}

// MoveCard é atômico: atualiza o card, incrementa version e grava card.moved na mesma transação (RF02).
func (s *Store) MoveCard(ctx context.Context, origin, boardID, cardID, actor string, body map[string]any) (Card, error) {
	var out Card
	err := s.WithTx(ctx, origin, func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		cur, err := getCard(ctx, tx, boardID, cardID, true)
		if err != nil {
			return err
		}
		ver, ok := body["version"].(float64)
		if !ok || ver < 1 {
			return Invalid("'version' é obrigatório.")
		}
		if int(ver) != cur.Version {
			return Conflict("O card")
		}
		colID, _ := body["column_id"].(string)
		col, err := getColumn(ctx, tx, boardID, colID)
		if err != nil {
			return err
		}
		pos, err := asPosition(body["position"])
		if err != nil {
			return err
		}
		if col.ID != cur.ColumnID {
			if err := checkWip(ctx, tx, col); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, `UPDATE cards SET column_id=$2, position=$3, version=version+1, updated_at=now() WHERE id=$1`,
			cardID, col.ID, pos); err != nil {
			return err
		}
		out, _ = getCard(ctx, tx, boardID, cardID, false)
		if err := emit(ctx, tx, boardID, "card.moved", "card", &cardID,
			map[string]any{"card": out, "from_column_id": cur.ColumnID, "to_column_title": col.Title}, actor, "user"); err != nil {
			return err
		}
		moved, err := rebalance(ctx, tx, boardID, col.ID, actor)
		if err != nil {
			return err
		}
		if moved {
			out, _ = getCard(ctx, tx, boardID, cardID, false)
		}
		return nil
	})
	return out, err
}

// minGap: abaixo disso a coluna é renumerada. Soltar cards sempre no mesmo lugar divide a distância por 2
// a cada vez; sem isso, por volta da 40ª vez o numeric(24,10) arredonda e dois cards ficam com a mesma
// posição (ordem instável). Encontrado nos testes funcionais do Item 6.
const minGap = 1e-3

// rebalance renumera a coluna (Step, 2*Step, ...) mantendo a ordem atual, na mesma transação. A versão dos
// cards não muda (só a posição), para não gerar conflito em quem está editando; os clientes recebem card.updated.
func rebalance(ctx context.Context, tx *Tx, boardID, columnID, actor string) (bool, error) {
	rows, err := tx.Query(ctx, `SELECT id::text, position::float8 FROM cards WHERE column_id=$1 AND deleted_at IS NULL ORDER BY position, updated_at DESC`, columnID)
	if err != nil {
		return false, err
	}
	type item struct {
		id  string
		pos float64
	}
	var list []item
	tight := false
	for rows.Next() {
		var it item
		if err := rows.Scan(&it.id, &it.pos); err != nil {
			rows.Close()
			return false, err
		}
		if n := len(list); n > 0 && it.pos-list[n-1].pos < minGap {
			tight = true
		}
		list = append(list, it)
	}
	rows.Close()
	if err := rows.Err(); err != nil || !tight {
		return false, err
	}
	for i, it := range list {
		p := float64(i+1) * Step
		if p == it.pos {
			continue
		}
		if _, err := tx.Exec(ctx, `UPDATE cards SET position=$2, updated_at=now() WHERE id=$1`, it.id, p); err != nil {
			return false, err
		}
		c, err := getCard(ctx, tx, boardID, it.id, false)
		if err != nil {
			return false, err
		}
		id := it.id
		if err := emit(ctx, tx, boardID, "card.updated", "card", &id, map[string]any{"card": c, "rebalanced": true}, actor, "system"); err != nil {
			return false, err
		}
	}
	return true, nil
}

// ---------------------------------------------------------------- idempotência

func (s *Store) IdemGet(ctx context.Context, key, route string) (int, []byte, bool) {
	var status int
	var body []byte
	err := s.Pool.QueryRow(ctx, `SELECT status, body FROM idempotency_keys WHERE key=$1 AND route=$2`, key, route).Scan(&status, &body)
	return status, body, err == nil
}

func (s *Store) IdemPut(ctx context.Context, key, route string, status int, body []byte) {
	_, _ = s.Pool.Exec(ctx, `INSERT INTO idempotency_keys(key, route, status, body) VALUES($1,$2,$3,$4::jsonb) ON CONFLICT DO NOTHING`,
		key, route, status, string(body))
}
