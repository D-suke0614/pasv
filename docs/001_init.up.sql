-- =============================================================================
-- 配当管理アプリ  初期スキーマ
-- Migration: 001_init
-- Target: PostgreSQL 16+ (Neon)
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 拡張
-- -----------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- gen_random_uuid()
CREATE EXTENSION IF NOT EXISTS pg_trgm;    -- 銘柄名の部分一致検索

-- -----------------------------------------------------------------------------
-- 共通: updated_at 自動更新
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- -----------------------------------------------------------------------------
-- 共通: 通貨コード ドメイン (ISO 4217)
-- CHAR(3) は空白padding と bpchar 比較の癖があるため TEXT + CHECK を用いる
-- -----------------------------------------------------------------------------
CREATE DOMAIN currency_code AS TEXT
    CHECK (VALUE ~ '^[A-Z]{3}$');


-- =============================================================================
-- users : ユーザ
--   Neon Auth の内部テーブルには FK を張らず、auth_user_id で紐付ける。
--   ログイン時に UPSERT する（同一DB内なので同期遅延は発生しない）。
-- =============================================================================
CREATE TABLE users (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    auth_user_id    TEXT NOT NULL,
    email           TEXT NOT NULL,
    display_name    TEXT,
    base_currency   currency_code NOT NULL DEFAULT 'JPY',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT users_auth_user_id_key UNIQUE (auth_user_id)
);

CREATE TRIGGER users_set_updated_at
    BEFORE UPDATE ON users
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

COMMENT ON COLUMN users.auth_user_id IS 'Neon Auth 側のユーザID。認証基盤を差し替える場合はこの列のみ更新すればよい';
COMMENT ON COLUMN users.base_currency IS '集計時の基準通貨。MVPでは JPY 固定運用';


-- =============================================================================
-- accounts : 証券口座（税制区分を保持）
-- =============================================================================
CREATE TABLE accounts (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    broker          TEXT,
    tax_type        TEXT NOT NULL,
    sort_order      INTEGER NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT accounts_tax_type_check CHECK (
        tax_type IN ('nisa_growth', 'nisa_tsumitate', 'specific', 'general', 'ideco')
    ),
    CONSTRAINT accounts_name_not_blank CHECK (btrim(name) <> ''),
    CONSTRAINT accounts_user_name_key UNIQUE (user_id, name),

    -- 子テーブルからの複合FKターゲット（user_id 非正規化の整合性担保に使用）
    CONSTRAINT accounts_id_user_id_key UNIQUE (id, user_id)
);

CREATE INDEX accounts_user_id_idx ON accounts (user_id);

CREATE TRIGGER accounts_set_updated_at
    BEFORE UPDATE ON accounts
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

COMMENT ON COLUMN accounts.tax_type IS 'nisa_growth=NISA成長投資枠 / nisa_tsumitate=NISAつみたて投資枠 / specific=特定口座 / general=一般口座 / ideco=iDeCo';


-- =============================================================================
-- securities : 銘柄マスタ（全ユーザ共有 / user_id を持たない）
-- =============================================================================
CREATE TABLE securities (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    symbol          TEXT NOT NULL,
    market          TEXT NOT NULL,
    quote_symbol    TEXT,
    name            TEXT NOT NULL,
    name_kana       TEXT,
    asset_type      TEXT NOT NULL,
    currency        currency_code NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT securities_asset_type_check CHECK (
        asset_type IN ('stock', 'etf', 'fund', 'reit')
    ),
    CONSTRAINT securities_symbol_not_blank CHECK (btrim(symbol) <> ''),
    CONSTRAINT securities_symbol_market_key UNIQUE (symbol, market)
);

-- 銘柄検索用（部分一致）
CREATE INDEX securities_name_trgm_idx      ON securities USING GIN (name gin_trgm_ops);
CREATE INDEX securities_name_kana_trgm_idx ON securities USING GIN (name_kana gin_trgm_ops);
CREATE INDEX securities_symbol_idx         ON securities (upper(symbol) text_pattern_ops);

CREATE TRIGGER securities_set_updated_at
    BEFORE UPDATE ON securities
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

COMMENT ON COLUMN securities.symbol       IS '表示用シンボル。日本株は証券コード（例: 8058）、米国株はティッカー（例: AAPL）';
COMMENT ON COLUMN securities.quote_symbol IS '価格取得プロバイダ向けシンボル（例: Yahoo なら 8058.T）。NULL の場合は symbol を使用';
COMMENT ON COLUMN securities.market       IS 'TSE / NASDAQ / NYSE / ARCA / FUND_JP など';
COMMENT ON COLUMN securities.currency     IS '銘柄の建値通貨。配当の受取通貨とは独立（dividends.currency 参照）';


-- =============================================================================
-- holdings : 保有（口座 × 銘柄）
--   user_id を非正規化して保持し、複合FKで accounts.user_id との一致を強制する。
--   これにより「JOIN 忘れによるユーザ跨ぎ」をスキーマレベルで防ぐ。
-- =============================================================================
CREATE TABLE holdings (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL,
    account_id      UUID NOT NULL,
    security_id     UUID NOT NULL REFERENCES securities(id) ON DELETE RESTRICT,
    quantity        NUMERIC(20, 5) NOT NULL,
    avg_cost        NUMERIC(20, 5) NOT NULL,
    note            TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT holdings_account_fk FOREIGN KEY (account_id, user_id)
        REFERENCES accounts (id, user_id) ON DELETE CASCADE,
    CONSTRAINT holdings_quantity_check CHECK (quantity > 0),
    -- NUMERIC(20,0) は小数を「静かに四捨五入」してしまうため、
    -- スケールを持たせた上で CHECK により明示的に拒否する。
    -- 将来 端株を扱う場合はこの CHECK を DROP するだけでよい。
    CONSTRAINT holdings_quantity_integer CHECK (quantity = trunc(quantity)),
    CONSTRAINT holdings_avg_cost_check CHECK (avg_cost >= 0),
    CONSTRAINT holdings_account_security_key UNIQUE (account_id, security_id)
);

CREATE INDEX holdings_user_id_idx     ON holdings (user_id);
CREATE INDEX holdings_security_id_idx ON holdings (security_id);

CREATE TRIGGER holdings_set_updated_at
    BEFORE UPDATE ON holdings
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

COMMENT ON COLUMN holdings.quantity IS '株数・口数。CHECK により整数のみを許容（端株・小数口は非対応）。端株対応時は holdings_quantity_integer を DROP する';
COMMENT ON COLUMN holdings.avg_cost IS '平均取得単価。通貨は securities.currency に従う';


-- =============================================================================
-- dividends : 配当受取記録
--   holdings は参照しない（売却後も履歴を保持するため）
-- =============================================================================
CREATE TABLE dividends (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL,
    account_id      UUID NOT NULL,
    security_id     UUID NOT NULL REFERENCES securities(id) ON DELETE RESTRICT,
    pay_date        DATE NOT NULL,
    currency        currency_code NOT NULL,
    gross_amount    NUMERIC(20, 5) NOT NULL,
    net_amount      NUMERIC(20, 5) NOT NULL,
    foreign_tax     NUMERIC(20, 5),
    domestic_tax    NUMERIC(20, 5),
    fx_rate         NUMERIC(20, 5),
    note            TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT dividends_account_fk FOREIGN KEY (account_id, user_id)
        REFERENCES accounts (id, user_id) ON DELETE CASCADE,
    CONSTRAINT dividends_gross_check       CHECK (gross_amount >= 0),
    CONSTRAINT dividends_net_check         CHECK (net_amount >= 0),
    CONSTRAINT dividends_net_le_gross      CHECK (net_amount <= gross_amount),
    CONSTRAINT dividends_foreign_tax_check CHECK (foreign_tax  IS NULL OR foreign_tax  >= 0),
    CONSTRAINT dividends_domestic_tax_check CHECK (domestic_tax IS NULL OR domestic_tax >= 0),
    CONSTRAINT dividends_fx_rate_check     CHECK (fx_rate IS NULL OR fx_rate > 0)
);

-- 一覧表示（支払日降順）と年次集計の主経路
CREATE INDEX dividends_user_pay_date_idx     ON dividends (user_id, pay_date DESC);
CREATE INDEX dividends_user_security_idx     ON dividends (user_id, security_id, pay_date DESC);
CREATE INDEX dividends_account_pay_date_idx  ON dividends (account_id, pay_date DESC);

CREATE TRIGGER dividends_set_updated_at
    BEFORE UPDATE ON dividends
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

COMMENT ON COLUMN dividends.pay_date     IS '支払日（入金日）。年次集計の基準日はこれを用いる';
COMMENT ON COLUMN dividends.currency     IS '受取通貨。円貨決済を選択した米国株など、securities.currency と異なる場合がある';
COMMENT ON COLUMN dividends.gross_amount IS '額面（税引前）';
COMMENT ON COLUMN dividends.net_amount   IS '実受取額（税引後）。NISA口座では gross と同額になる';
COMMENT ON COLUMN dividends.fx_rate      IS '受取時の適用為替レート。MVPでは未使用（常にNULL）。将来の確定実績表示用に確保';


-- =============================================================================
-- corporate_actions : 株式分割・併合の履歴（全ユーザ共有）
-- =============================================================================
CREATE TABLE corporate_actions (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    security_id     UUID NOT NULL REFERENCES securities(id) ON DELETE CASCADE,
    action_type     TEXT NOT NULL,
    effective_date  DATE NOT NULL,
    ratio_before    NUMERIC(20, 5) NOT NULL,
    ratio_after     NUMERIC(20, 5) NOT NULL,
    note            TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT corporate_actions_type_check CHECK (
        action_type IN ('split', 'reverse_split')
    ),
    CONSTRAINT corporate_actions_ratio_before_check CHECK (ratio_before > 0),
    CONSTRAINT corporate_actions_ratio_after_check  CHECK (ratio_after  > 0),
    CONSTRAINT corporate_actions_key UNIQUE (security_id, effective_date, action_type)
);

CREATE INDEX corporate_actions_security_date_idx
    ON corporate_actions (security_id, effective_date);

COMMENT ON TABLE  corporate_actions IS '分割・併合の事実を記録する。数量を書き換えるだけでは過去の1株あたり配当を復元できなくなるため、履歴を必ず残す';
COMMENT ON COLUMN corporate_actions.ratio_before IS '分割前の株数。1:2 分割なら 1';
COMMENT ON COLUMN corporate_actions.ratio_after  IS '分割後の株数。1:2 分割なら 2';


-- =============================================================================
-- corporate_action_applications : 分割の保有への適用記録
--   同一の分割が同一保有に二重適用されるのを防ぎ、取り消しを可能にする
-- =============================================================================
CREATE TABLE corporate_action_applications (
    corporate_action_id UUID NOT NULL REFERENCES corporate_actions(id) ON DELETE CASCADE,
    holding_id          UUID NOT NULL REFERENCES holdings(id) ON DELETE CASCADE,
    quantity_before     NUMERIC(20, 5) NOT NULL,
    quantity_after      NUMERIC(20, 5) NOT NULL,
    avg_cost_before     NUMERIC(20, 5) NOT NULL,
    avg_cost_after      NUMERIC(20, 5) NOT NULL,
    applied_at          TIMESTAMPTZ NOT NULL DEFAULT now(),

    PRIMARY KEY (corporate_action_id, holding_id)
);

COMMENT ON TABLE corporate_action_applications IS '適用前後の値を保持することで、誤登録時に元の値へ復元できる';


-- =============================================================================
-- price_cache : 現在価格キャッシュ（全ユーザ共有 / 1銘柄1レコード）
-- =============================================================================
CREATE TABLE price_cache (
    security_id     UUID PRIMARY KEY REFERENCES securities(id) ON DELETE CASCADE,
    price           NUMERIC(20, 5) NOT NULL,
    currency        currency_code NOT NULL,
    source          TEXT NOT NULL,
    quoted_at       TIMESTAMPTZ,
    fetched_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT price_cache_price_check CHECK (price >= 0)
);

CREATE INDEX price_cache_fetched_at_idx ON price_cache (fetched_at);

COMMENT ON COLUMN price_cache.source    IS '取得元識別子（例: yahoo）。プロバイダ差し替え時の判別に使用';
COMMENT ON COLUMN price_cache.quoted_at IS 'プロバイダが返した価格の時刻。取得時刻(fetched_at)とは別';
COMMENT ON COLUMN price_cache.fetched_at IS '取得時刻。1日1回取得の判定に使用する';


-- =============================================================================
-- fx_rate_cache : 為替レートキャッシュ（全ユーザ共有）
-- =============================================================================
CREATE TABLE fx_rate_cache (
    base_currency   currency_code NOT NULL,
    quote_currency  currency_code NOT NULL,
    rate            NUMERIC(20, 5) NOT NULL,
    source          TEXT NOT NULL,
    fetched_at      TIMESTAMPTZ NOT NULL DEFAULT now(),

    PRIMARY KEY (base_currency, quote_currency),
    CONSTRAINT fx_rate_cache_rate_check CHECK (rate > 0),
    CONSTRAINT fx_rate_cache_distinct_check CHECK (base_currency <> quote_currency)
);

COMMENT ON TABLE fx_rate_cache IS 'F-07 の円換算表示に使用。価格と同じく1日1回取得';

COMMIT;
