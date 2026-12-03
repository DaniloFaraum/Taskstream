package store

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
)

// Link é um link secundário de acesso (RF06). Só o hash do token é guardado.
type Link struct {
	ID        string     `json:"id"`
	Role      string     `json:"role"`
	Label     *string    `json:"label"`
	CreatedAt time.Time  `json:"created_at"`
	RevokedAt *time.Time `json:"revoked_at"`
}

// resolveLink resolve o token de um link secundário NÃO revogado.
func (s *Store) resolveLink(ctx context.Context, token string) (Resolved, error) {
	var r Resolved
	err := s.Pool.QueryRow(ctx, `SELECT board_id::text, role::text, id::text FROM board_links WHERE token_hash=$1 AND revoked_at IS NULL`,
		Hash(token)).Scan(&r.BoardID, &r.Role, &r.LinkID)
	if errors.Is(err, pgx.ErrNoRows) {
		return Resolved{}, Err(401, "Token inválido ou revogado", "")
	}
	return r, err
}

func (s *Store) ListLinks(ctx context.Context, boardID string) ([]Link, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id::text, role::text, label, created_at, revoked_at FROM board_links WHERE board_id=$1 ORDER BY created_at`, boardID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Link{}
	for rows.Next() {
		var l Link
		if err := rows.Scan(&l.ID, &l.Role, &l.Label, &l.CreatedAt, &l.RevokedAt); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

// CreateLink gera um link somente leitura. O token é devolvido uma única vez.
func (s *Store) CreateLink(ctx context.Context, boardID string, role, rawLabel any) (Link, string, error) {
	if role != "viewer" {
		return Link{}, "", Invalid("Somente links 'viewer' (somente leitura) podem ser gerados.")
	}
	var label *string
	if rawLabel != nil {
		l, err := cleanTitle(rawLabel, 60, "label")
		if err != nil {
			return Link{}, "", err
		}
		label = &l
	}
	token := NewToken()
	var l Link
	err := s.Pool.QueryRow(ctx, `INSERT INTO board_links(board_id, token_hash, role, label) VALUES($1,$2,'viewer',$3)
		RETURNING id::text, role::text, label, created_at, revoked_at`, boardID, Hash(token), label).
		Scan(&l.ID, &l.Role, &l.Label, &l.CreatedAt, &l.RevokedAt)
	return l, token, mapErr(err)
}

// RevokeLink revoga (idempotente) e derruba as conexões em tempo real do link.
func (s *Store) RevokeLink(ctx context.Context, boardID, linkID string) error {
	var id string
	err := s.Pool.QueryRow(ctx, `UPDATE board_links SET revoked_at=COALESCE(revoked_at, now()) WHERE id=$1 AND board_id=$2 RETURNING id::text`,
		linkID, boardID).Scan(&id)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return Err(404, "Link não encontrado", "")
		}
		return mapErr(err)
	}
	if s.OnRevoke != nil {
		s.OnRevoke(boardID, linkID)
	}
	return nil
}

// OldestSeq devolve o menor seq ainda dentro da retenção (30 dias). Sem eventos => 1.
func (s *Store) OldestSeq(ctx context.Context, boardID string, days int) (int64, error) {
	var n int64
	err := s.Pool.QueryRow(ctx, `SELECT COALESCE(MIN(seq),1) FROM board_events WHERE board_id=$1 AND created_at >= now() - make_interval(days => $2)`,
		boardID, days).Scan(&n)
	return n, err
}
