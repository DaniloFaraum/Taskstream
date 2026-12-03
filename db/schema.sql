-- =====================================================================
-- TaskStream - Modelo de dados (PostgreSQL 16)
-- Entrega 1 - Arquitetura, modelo de dados e contratos principais
-- Versão 0.1 - 17/10/2026
-- =====================================================================
-- Princípios:
--   * Nenhum token de acesso é armazenado em claro: guarda-se apenas o SHA-256 (hex).
--   * Cards e colunas usam "position" numérico (ordenação fracionária) para
--     reordenar sem reescrever a coluna inteira.
--   * Toda alteração gera um registro em board_events com seq crescente por quadro,
--     base do replay após reconexão (RNF06).
--   * Conteúdo protegido por E2EE é armazenado como ciphertext (RNF04).
--   * Preferências locais (Quadros recentes, favoritos) NÃO ficam no servidor.

CREATE TYPE link_role     AS ENUM ('editor', 'viewer');
CREATE TYPE actor_type    AS ENUM ('user', 'cli', 'integration', 'system');
CREATE TYPE provider_type AS ENUM ('trello', 'jira', 'github', 'gcal');
CREATE TYPE job_status    AS ENUM ('queued', 'running', 'completed', 'failed');

-- ---------------------------------------------------------------------
-- Quadros e acesso
-- ---------------------------------------------------------------------
CREATE TABLE boards (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    token_hash        text NOT NULL UNIQUE,            -- SHA-256 do token do link de edição
    admin_hash        text NOT NULL,                   -- SHA-256 do token de administração
    title             text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 120),
    is_encrypted      boolean NOT NULL DEFAULT false,  -- E2EE (Premium)
    kdf_params        jsonb,                           -- algoritmo, salt, custo do Argon2id
    password_verifier text,                            -- verificador derivado; não revela a chave
    version           integer NOT NULL DEFAULT 1,
    created_at        timestamptz NOT NULL DEFAULT now(),
    updated_at        timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT boards_e2ee_consistente
        CHECK (NOT is_encrypted OR (kdf_params IS NOT NULL AND password_verifier IS NOT NULL))
);

CREATE TABLE board_links (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id    uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    token_hash  text NOT NULL UNIQUE,
    role        link_role NOT NULL,                    -- 'viewer' = somente leitura (RF06)
    label       text,
    created_at  timestamptz NOT NULL DEFAULT now(),
    revoked_at  timestamptz
);
CREATE INDEX board_links_board_idx ON board_links(board_id);

CREATE TABLE cli_tokens (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id     uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    token_hash   text NOT NULL UNIQUE,
    name         text NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now(),
    last_used_at timestamptz,
    revoked_at   timestamptz
);

-- ---------------------------------------------------------------------
-- Conteúdo do Kanban
-- ---------------------------------------------------------------------
CREATE TABLE columns (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id    uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    title       text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 80),
    position    numeric(24,10) NOT NULL,
    wip_limit   integer CHECK (wip_limit IS NULL OR wip_limit > 0),
    version     integer NOT NULL DEFAULT 1,
    created_at  timestamptz NOT NULL DEFAULT now(),
    updated_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (board_id, position)
);

CREATE TABLE cards (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id     uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    column_id    uuid NOT NULL REFERENCES columns(id) ON DELETE RESTRICT,
    card_key     text,                                  -- código curto NÃO cifrado (ex.: TS-42), usado pelas automações
    title        text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 200),
    description  text,                                  -- ciphertext quando is_encrypted = true
    is_encrypted boolean NOT NULL DEFAULT false,
    position     numeric(24,10) NOT NULL,
    due_at       timestamptz,                           -- sincronizado com Google Calendar (RF14)
    version      integer NOT NULL DEFAULT 1,            -- controle otimista de concorrência
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz                            -- exclusão lógica (permite replay/desfazer)
);
CREATE UNIQUE INDEX cards_board_key_uq ON cards(board_id, card_key) WHERE card_key IS NOT NULL;
CREATE INDEX cards_board_column_idx ON cards(board_id, column_id, position) WHERE deleted_at IS NULL;
CREATE INDEX cards_due_idx ON cards(due_at) WHERE due_at IS NOT NULL AND deleted_at IS NULL;

CREATE TABLE labels (
    id        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id  uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    name      text NOT NULL,
    color     text NOT NULL CHECK (color ~ '^#[0-9A-Fa-f]{6}$'),
    UNIQUE (board_id, name)
);

CREATE TABLE card_labels (
    card_id  uuid NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
    label_id uuid NOT NULL REFERENCES labels(id) ON DELETE CASCADE,
    PRIMARY KEY (card_id, label_id)
);

CREATE TABLE card_comments (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    card_id      uuid NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
    author_name  text NOT NULL,
    body         text NOT NULL,                         -- ciphertext quando o quadro é E2EE
    created_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz
);

CREATE TABLE card_attachments (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    card_id     uuid NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
    file_name   text NOT NULL,
    mime_type   text NOT NULL,
    size_bytes  bigint NOT NULL CHECK (size_bytes >= 0),
    storage_key text NOT NULL,                          -- chave no bucket S3 (não é URL pública)
    created_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Eventos em tempo real (replay e notificações)
-- ---------------------------------------------------------------------
CREATE TABLE board_events (
    board_id     uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    seq          bigint NOT NULL,                       -- sequência crescente por quadro
    actor_type   actor_type NOT NULL,
    actor_label  text NOT NULL,                         -- ex.: 'Camila', 'GitHub PR #42', 'CLI'
    event_type   text NOT NULL,                         -- ex.: card.moved, column.created
    entity_type  text NOT NULL,
    entity_id    uuid,
    payload      jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at   timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (board_id, seq)
);
-- Retenção sugerida: 30 dias de eventos; além disso o cliente faz reload completo do snapshot.

-- ---------------------------------------------------------------------
-- Integrações e automações
-- ---------------------------------------------------------------------
CREATE TABLE integrations (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id            uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    provider            provider_type NOT NULL,
    external_account_id text,
    credentials_enc     bytea NOT NULL,                 -- tokens OAuth cifrados (chave em KMS/variável segura)
    status              text NOT NULL DEFAULT 'active' CHECK (status IN ('active','error','revoked')),
    created_at          timestamptz NOT NULL DEFAULT now(),
    revoked_at          timestamptz
);

CREATE TABLE external_refs (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id        uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    integration_id  uuid REFERENCES integrations(id) ON DELETE SET NULL,
    provider        provider_type NOT NULL,
    external_type   text NOT NULL,                      -- 'card', 'list', 'issue', 'calendar_event'
    external_id     text NOT NULL,
    internal_type   text NOT NULL CHECK (internal_type IN ('card','column')),
    internal_id     uuid NOT NULL,
    last_synced_at  timestamptz,
    UNIQUE (board_id, provider, external_type, external_id)  -- garante importação idempotente
);

CREATE TABLE automation_rules (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id          uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    integration_id    uuid NOT NULL REFERENCES integrations(id) ON DELETE CASCADE,
    trigger_event     text NOT NULL,                    -- ex.: 'github.pull_request.opened', 'github.pull_request.closed'
    match_pattern     text NOT NULL,                    -- ex.: 'TS-\d+' aplicado ao título/branch do PR
    target_column_id  uuid NOT NULL REFERENCES columns(id) ON DELETE CASCADE,
    enabled           boolean NOT NULL DEFAULT true
);

CREATE TABLE webhook_deliveries (
    delivery_id  text PRIMARY KEY,                      -- X-GitHub-Delivery: impede reprocessamento
    provider     provider_type NOT NULL,
    board_id     uuid REFERENCES boards(id) ON DELETE SET NULL,
    event_type   text NOT NULL,
    status       text NOT NULL CHECK (status IN ('received','processed','ignored','failed')),
    error        text,
    received_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE import_jobs (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    board_id       uuid NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
    provider       provider_type NOT NULL CHECK (provider IN ('trello','jira')),
    status         job_status NOT NULL DEFAULT 'queued',
    stats          jsonb NOT NULL DEFAULT '{}'::jsonb,  -- {columns, cards, attachments, skipped}
    error_summary  text,
    created_at     timestamptz NOT NULL DEFAULT now(),
    finished_at    timestamptz
);
