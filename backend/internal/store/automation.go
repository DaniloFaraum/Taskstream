package store

import (
	"context"
	"errors"
	"regexp"
	"time"

	"github.com/jackc/pgx/v5"
)

// Ponto de extensão do GitHub (RF12): integração com segredo próprio, regras de automação e
// registro de entregas do webhook (deduplicação por X-GitHub-Delivery).

type Integration struct {
	ID        string     `json:"id"`
	Provider  string     `json:"provider"`
	Status    string     `json:"status"`
	CreatedAt time.Time  `json:"created_at"`
	RevokedAt *time.Time `json:"revoked_at"`
}

const integrationCols = `id::text, provider::text, status, created_at, revoked_at`

func scanIntegration(r pgx.Row) (Integration, error) {
	var i Integration
	err := r.Scan(&i.ID, &i.Provider, &i.Status, &i.CreatedAt, &i.RevokedAt)
	return i, err
}

// CreateIntegration guarda as credenciais JÁ cifradas (credentials_enc); o Store nunca vê o segredo em claro.
func (s *Store) CreateIntegration(ctx context.Context, boardID, provider string, credentialsEnc []byte) (Integration, error) {
	i, err := scanIntegration(s.Pool.QueryRow(ctx, `INSERT INTO integrations(board_id, provider, credentials_enc) VALUES($1,$2::provider_type,$3) RETURNING `+integrationCols,
		boardID, provider, credentialsEnc))
	return i, mapErr(err)
}

func (s *Store) ListIntegrations(ctx context.Context, boardID string) ([]Integration, error) {
	rows, err := s.Pool.Query(ctx, `SELECT `+integrationCols+` FROM integrations WHERE board_id=$1 ORDER BY created_at`, boardID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Integration{}
	for rows.Next() {
		i, err := scanIntegration(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, i)
	}
	return out, rows.Err()
}

func (s *Store) RevokeIntegration(ctx context.Context, boardID, id string) error {
	var x string
	err := s.Pool.QueryRow(ctx, `UPDATE integrations SET status='revoked', revoked_at=COALESCE(revoked_at, now()) WHERE id=$1 AND board_id=$2 RETURNING id::text`,
		id, boardID).Scan(&x)
	if errors.Is(err, pgx.ErrNoRows) {
		return Err(404, "Integração não encontrada", "")
	}
	return mapErr(err)
}

// ActiveIntegration devolve quadro e credenciais cifradas de uma integração ativa.
func (s *Store) ActiveIntegration(ctx context.Context, id, provider string) (boardID string, credentialsEnc []byte, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT board_id::text, credentials_enc FROM integrations WHERE id=$1 AND provider=$2::provider_type AND status='active'`,
		id, provider).Scan(&boardID, &credentialsEnc)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", nil, Err(404, "Integração não encontrada", "")
	}
	return boardID, credentialsEnc, mapErr(err)
}

// ---------------------------------------------------------------- regras

type Rule struct {
	ID             string `json:"id"`
	IntegrationID  string `json:"integration_id"`
	TriggerEvent   string `json:"trigger_event"`
	MatchPattern   string `json:"match_pattern"`
	TargetColumnID string `json:"target_column_id"`
	Enabled        bool   `json:"enabled"`
}

var Triggers = map[string]bool{"github.pull_request.opened": true, "github.pull_request.closed": true}

const ruleCols = `id::text, integration_id::text, trigger_event, match_pattern, target_column_id::text, enabled`

func scanRule(r pgx.Row) (Rule, error) {
	var x Rule
	err := r.Scan(&x.ID, &x.IntegrationID, &x.TriggerEvent, &x.MatchPattern, &x.TargetColumnID, &x.Enabled)
	return x, err
}

func (s *Store) CreateRule(ctx context.Context, boardID string, body map[string]any) (Rule, error) {
	trig, _ := body["trigger_event"].(string)
	if !Triggers[trig] {
		return Rule{}, Invalid("'trigger_event' deve ser github.pull_request.opened ou github.pull_request.closed.")
	}
	pat, _ := body["match_pattern"].(string)
	if pat == "" {
		pat = `TS-\d+`
	}
	if len([]rune(pat)) > 120 {
		return Rule{}, Invalid("'match_pattern' excede 120 caracteres.")
	}
	if _, err := regexp.Compile(pat); err != nil {
		return Rule{}, Invalid("'match_pattern' não é uma expressão regular válida.")
	}
	colID, _ := body["target_column_id"].(string)
	if _, err := getColumn(ctx, s.Pool, boardID, colID); err != nil {
		return Rule{}, Invalid("'target_column_id' não é uma coluna deste quadro.")
	}
	integ, _ := body["integration_id"].(string)
	if integ == "" { // contrato da Entrega 1 não traz o campo: usa a integração GitHub ativa mais recente
		err := s.Pool.QueryRow(ctx, `SELECT id::text FROM integrations WHERE board_id=$1 AND provider='github' AND status='active' ORDER BY created_at DESC LIMIT 1`, boardID).Scan(&integ)
		if errors.Is(err, pgx.ErrNoRows) {
			return Rule{}, Invalid("Crie a integração com o GitHub antes das regras.")
		}
		if err != nil {
			return Rule{}, err
		}
	}
	r, err := scanRule(s.Pool.QueryRow(ctx, `INSERT INTO automation_rules(board_id, integration_id, trigger_event, match_pattern, target_column_id)
		SELECT $1, i.id, $3, $4, $5 FROM integrations i WHERE i.id=$2 AND i.board_id=$1 AND i.status='active' RETURNING `+ruleCols,
		boardID, integ, trig, pat, colID))
	if errors.Is(err, pgx.ErrNoRows) {
		return Rule{}, Invalid("'integration_id' não é uma integração ativa deste quadro.")
	}
	return r, mapErr(err)
}

func (s *Store) ListRules(ctx context.Context, boardID string) ([]Rule, error) {
	return s.rules(ctx, `SELECT `+ruleCols+` FROM automation_rules WHERE board_id=$1 ORDER BY trigger_event, id`, boardID)
}

// RulesFor devolve as regras ativas de uma integração para um gatilho.
func (s *Store) RulesFor(ctx context.Context, integrationID, trigger string) ([]Rule, error) {
	return s.rules(ctx, `SELECT `+ruleCols+` FROM automation_rules WHERE integration_id=$1 AND trigger_event=$2 AND enabled`, integrationID, trigger)
}

func (s *Store) rules(ctx context.Context, sql string, args ...any) ([]Rule, error) {
	rows, err := s.Pool.Query(ctx, sql, args...)
	if err != nil {
		return nil, mapErr(err)
	}
	defer rows.Close()
	out := []Rule{}
	for rows.Next() {
		r, err := scanRule(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

func (s *Store) DeleteRule(ctx context.Context, boardID, id string) error {
	tag, err := s.Pool.Exec(ctx, `DELETE FROM automation_rules WHERE id=$1 AND board_id=$2`, id, boardID)
	if err != nil {
		return mapErr(err)
	}
	if tag.RowsAffected() == 0 {
		return Err(404, "Regra não encontrada", "")
	}
	return nil
}

// ---------------------------------------------------------------- entregas do webhook

// RecordDelivery registra a entrega; false = já recebida antes (não reprocessar).
func (s *Store) RecordDelivery(ctx context.Context, deliveryID, provider, boardID, eventType string) (bool, error) {
	tag, err := s.Pool.Exec(ctx, `INSERT INTO webhook_deliveries(delivery_id, provider, board_id, event_type, status) VALUES($1,$2::provider_type,$3,$4,'received')
		ON CONFLICT (delivery_id) DO NOTHING`, deliveryID, provider, boardID, eventType)
	if err != nil {
		return false, mapErr(err)
	}
	return tag.RowsAffected() == 1, nil
}

func (s *Store) FinishDelivery(ctx context.Context, deliveryID, status, errText string) error {
	var e *string
	if errText != "" {
		e = &errText
	}
	_, err := s.Pool.Exec(ctx, `UPDATE webhook_deliveries SET status=$2, error=$3 WHERE delivery_id=$1`, deliveryID, status, e)
	return err
}

func (s *Store) DeliveryStatus(ctx context.Context, deliveryID string) (string, error) {
	var st string
	err := s.Pool.QueryRow(ctx, `SELECT status FROM webhook_deliveries WHERE delivery_id=$1`, deliveryID).Scan(&st)
	return st, mapErr(err)
}

// MoveByKey move o card TS-n para o fim da coluna alvo (ação das regras). false = nada a fazer.
func (s *Store) MoveByKey(ctx context.Context, boardID, cardKey, columnID, actor string) (bool, error) {
	ctx = WithActorType(ctx, "integration")
	moved := false
	err := s.WithTx(ctx, "", func(tx *Tx) error {
		if err := lockBoard(ctx, tx, boardID); err != nil {
			return err
		}
		var id string
		err := tx.QueryRow(ctx, `SELECT id::text FROM cards WHERE board_id=$1 AND card_key=$2 AND deleted_at IS NULL`, boardID, cardKey).Scan(&id)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil
		}
		if err != nil {
			return err
		}
		cur, err := getCard(ctx, tx, boardID, id, true)
		if err != nil {
			return err
		}
		if cur.ColumnID == columnID {
			return nil
		}
		col, err := getColumn(ctx, tx, boardID, columnID)
		if err != nil {
			return err
		}
		var pos float64
		if err := tx.QueryRow(ctx, `SELECT COALESCE(MAX(position),0)::float8+$2 FROM cards WHERE column_id=$1 AND deleted_at IS NULL`, columnID, Step).Scan(&pos); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `UPDATE cards SET column_id=$2, position=$3, version=version+1, updated_at=now() WHERE id=$1`, id, columnID, pos); err != nil {
			return err
		}
		out, _ := getCard(ctx, tx, boardID, id, false)
		moved = true
		return emit(ctx, tx, boardID, "card.moved", "card", &id,
			map[string]any{"card": out, "from_column_id": cur.ColumnID, "to_column_title": col.Title}, actor, "integration")
	})
	return moved, err
}
