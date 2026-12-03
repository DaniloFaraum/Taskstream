package store

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

// CLIToken é um token próprio da CLI (RF11), vinculado a um quadro com papel de editor.
// Como os demais tokens, só o SHA-256 fica no banco; o valor aparece uma única vez.
type CLIToken struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	CreatedAt  time.Time  `json:"created_at"`
	LastUsedAt *time.Time `json:"last_used_at"`
	RevokedAt  *time.Time `json:"revoked_at"`
}

const cliCols = `id::text, name, created_at, last_used_at, revoked_at`

func scanCLI(r pgx.Row) (CLIToken, error) {
	var t CLIToken
	err := r.Scan(&t.ID, &t.Name, &t.CreatedAt, &t.LastUsedAt, &t.RevokedAt)
	return t, err
}

func (s *Store) resolveCLI(ctx context.Context, token string) (Resolved, error) {
	var r Resolved
	err := s.Pool.QueryRow(ctx, `UPDATE cli_tokens SET last_used_at=now() WHERE token_hash=$1 AND revoked_at IS NULL
		RETURNING board_id::text, id::text, name`, Hash(token)).Scan(&r.BoardID, &r.LinkID, &r.Name)
	if errors.Is(err, pgx.ErrNoRows) {
		return Resolved{}, Err(401, "Token inválido ou revogado", "")
	}
	if err != nil {
		return Resolved{}, err
	}
	r.Role, r.Kind = "editor", "cli"
	return r, nil
}

func (s *Store) CreateCLIToken(ctx context.Context, boardID string, rawName any) (CLIToken, string, error) {
	name, err := cleanTitle(rawName, 60, "name")
	if err != nil {
		return CLIToken{}, "", err
	}
	token := NewToken()
	t, err := scanCLI(s.Pool.QueryRow(ctx, `INSERT INTO cli_tokens(board_id, token_hash, name) VALUES($1,$2,$3) RETURNING `+cliCols,
		boardID, Hash(token), name))
	return t, token, mapErr(err)
}

func (s *Store) ListCLITokens(ctx context.Context, boardID string) ([]CLIToken, error) {
	rows, err := s.Pool.Query(ctx, `SELECT `+cliCols+` FROM cli_tokens WHERE board_id=$1 ORDER BY created_at`, boardID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []CLIToken{}
	for rows.Next() {
		t, err := scanCLI(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// RevokeCLIToken é idempotente e derruba conexões WebSocket abertas com o token.
func (s *Store) RevokeCLIToken(ctx context.Context, boardID, id string) error {
	var x string
	err := s.Pool.QueryRow(ctx, `UPDATE cli_tokens SET revoked_at=COALESCE(revoked_at, now()) WHERE id=$1 AND board_id=$2 RETURNING id::text`,
		id, boardID).Scan(&x)
	if errors.Is(err, pgx.ErrNoRows) {
		return Err(404, "Token não encontrado", "")
	}
	if err != nil {
		return mapErr(err)
	}
	if s.OnRevoke != nil {
		s.OnRevoke(boardID, id)
	}
	return nil
}
