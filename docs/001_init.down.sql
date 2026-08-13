-- =============================================================================
-- 配当管理アプリ  初期スキーマ ロールバック
-- Migration: 001_init (down)
-- =============================================================================

BEGIN;

DROP TABLE IF EXISTS fx_rate_cache;
DROP TABLE IF EXISTS price_cache;
DROP TABLE IF EXISTS corporate_action_applications;
DROP TABLE IF EXISTS corporate_actions;
DROP TABLE IF EXISTS dividends;
DROP TABLE IF EXISTS holdings;
DROP TABLE IF EXISTS securities;
DROP TABLE IF EXISTS accounts;
DROP TABLE IF EXISTS users;

DROP DOMAIN IF EXISTS currency_code;
DROP FUNCTION IF EXISTS set_updated_at();

-- 拡張は他機能が依存する可能性があるため削除しない
-- DROP EXTENSION IF EXISTS pg_trgm;
-- DROP EXTENSION IF EXISTS pgcrypto;

COMMIT;
