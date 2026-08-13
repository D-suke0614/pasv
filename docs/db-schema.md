# Pasv DBスキーマ設計書

- **文書バージョン**: 1.1
- **作成日**: 2026-08-12
- **対象**: PostgreSQL 16+ (Neon)
- **対応する要件定義書**: v1.2
- **DDL**: `migrations/001_init.up.sql` / `migrations/001_init.down.sql`
- **検証状況**: PostgreSQL 16.14 上で適用・制約動作・性能を実測済み（§7）

---

## 1. 全体像

### 1.1 テーブル一覧

| テーブル | 役割 | スコープ | 増加量 |
|---|---|---|---|
| `users` | ユーザ | テナントルート | 極小 |
| `accounts` | 証券口座 | ユーザ固有 | 極小 |
| `securities` | 銘柄マスタ | **全ユーザ共有** | 約15,000行で頭打ち |
| `holdings` | 保有（口座 × 銘柄） | ユーザ固有 | 小 |
| `dividends` | 配当受取記録 | ユーザ固有 | **単調増加** |
| `corporate_actions` | 分割・併合の履歴 | **全ユーザ共有** | 極小 |
| `corporate_action_applications` | 分割の保有への適用記録 | ユーザ固有 | 極小 |
| `price_cache` | 現在価格キャッシュ | **全ユーザ共有** | 銘柄数と同数 |
| `fx_rate_cache` | 為替レートキャッシュ | **全ユーザ共有** | 数行 |

### 1.2 リレーション

```
users ──┬─< accounts ──┬─< holdings  >── securities ──┬── price_cache (1:1)
        │              │                              │
        │              └─< dividends >── securities   └─< corporate_actions
        │                                                      │
        └ (user_id を holdings / dividends に非正規化)          └─< corporate_action_applications >── holdings

fx_rate_cache （独立）
```

### 1.3 設計過程で追加した項目

設計を具体化する過程で、要件定義書 v1.1 に記載のなかった以下を追加した。**要件定義書 v1.2 へ反映済み。**

| 追加項目 | 理由 |
|---|---|
| `fx_rate_cache` テーブル | F-07（円換算表示）が現在レートを必要とするが、その取得・保持先が未定義だった |
| `securities.quote_symbol` | 表示用シンボル（8058）と価格取得用シンボル（8058.T）は別物であり、プロバイダ差し替え時に後者だけが変わる |
| `corporate_action_applications` テーブル | 分割の二重適用防止と、誤登録時の復元手段が未定義だった |
| `users.auth_user_id` | Neon Auth との接続方式が未定義だった（§2.1） |

---

## 2. 主要な設計判断

### 2.1 `users` を自前で持ち、Neon Auth には FK を張らない

```sql
CREATE TABLE users (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    auth_user_id  TEXT NOT NULL UNIQUE,   -- Neon Auth 側のID
    ...
);
```

**背景**: Neon Auth は 2026年1月に Stack Auth ベースから Better Auth ベースへ作り直され、ユーザ・セッション・組織はすべて `neon_auth.*` スキーマ内に直接置かれるようになった。旧方式にあった `users_sync` テーブルの非同期更新遅延は構造的に解消されている。したがって技術的には `neon_auth` 内のテーブルへ直接 FK を張ることが可能である。

**それでも自前テーブルを置く理由**:

1. **認証基盤の内部スキーマに依存しない。** Neon Auth は登場から約7ヶ月であり、その間に一度作り直されている。内部テーブル名やカラム構成に FK で結合すると、次の変更に巻き込まれる。
2. **アプリ固有の属性を持てる。** `base_currency` のような設定値は認証基盤の管轄外である。
3. **認証基盤の差し替えが `auth_user_id` の更新だけで済む。** Clerk 等へ移行する場合も、他テーブルへの影響がない。

**Clerk を採用しなかった判断との整合**: 技術選定時に Clerk を退けた理由は「ユーザデータが外部にあるため Webhook 同期が必要になり、同期漏れという故障点が生まれる」ことだった。本方式では認証情報が同一 DB 内にあるため、ログイン時の UPSERT は**ローカルなトランザクション一つ**で完結する。ネットワークも結果整合性も介在しないため、Neon Auth を選んだ利点はそのまま維持される。

**運用**: ログイン時に `auth_user_id` をキーとして UPSERT する。

```sql
INSERT INTO users (auth_user_id, email, display_name)
VALUES ($1, $2, $3)
ON CONFLICT (auth_user_id) DO UPDATE
    SET email = EXCLUDED.email, display_name = EXCLUDED.display_name
RETURNING id;
```

### 2.2 `user_id` を非正規化し、複合FKで整合性を強制する

`holdings` と `dividends` は `account_id` を持つため、本来 `user_id` は `accounts` を JOIN すれば得られる。しかしあえて `user_id` 列を重複して持たせている。

**理由**: ユーザ絞り込みに JOIN が必須だと、**JOIN を書き忘れた1本のクエリが他ユーザのデータ漏洩を招く**。金融情報を扱う以上、この故障モードは構造的に潰しておきたい。

**通常の非正規化との違い**: 単に列を増やすとデータ不整合のリスクが生まれるが、本設計では**複合外部キー**によってそれを封じている。

```sql
-- accounts 側に複合UNIQUEを用意
CONSTRAINT accounts_id_user_id_key UNIQUE (id, user_id)

-- holdings / dividends から複合FKで参照
CONSTRAINT holdings_account_fk FOREIGN KEY (account_id, user_id)
    REFERENCES accounts (id, user_id) ON DELETE CASCADE
```

これにより「口座Bは他人のものなのに `user_id` は自分」というレコードは**DBが物理的に受け付けない**。非正規化の利便性を、整合性を犠牲にせずに得ている。

> 検証済み: §7 TEST 2 にて他ユーザの口座への挿入が拒否されることを確認。

### 2.3 ENUM 型ではなく `TEXT` + `CHECK` を用いる

`tax_type`、`asset_type`、`action_type` はいずれも `TEXT` + `CHECK` 制約とした。

**理由**: PostgreSQL の ENUM 型は値の追加はできるが、**削除や並び替えができない**。税制改正で口座区分が変わる可能性を考えると、`CHECK` 制約を張り替えるだけで済む方式が扱いやすい。列挙値が数個のうちは性能差も無視できる。

### 2.4 数量は小数を「静かに丸めず」明示的に拒否する

要件では株数・口数を整数と定めたが、素直に `NUMERIC(20,0)` とすると**問題がある**。

PostgreSQL の `NUMERIC(20,0)` は小数入力を拒否せず、**四捨五入して黙って格納する**。`10.7` を入力すると警告なく `11` になり、ユーザは誤りに気づけない。

そこでスケールを持たせた上で `CHECK` により拒否する。

```sql
quantity NUMERIC(20, 5) NOT NULL,
CONSTRAINT holdings_quantity_integer CHECK (quantity = trunc(quantity))
```

**副次的な利点**: 将来 端株（米国株の小数点買付、DRIP、非整数比率の分割）へ対応する際、`ALTER TYPE` ではなく **`CHECK` 制約を DROP するだけ**で済む。型変更よりも安全かつ高速である。

> 検証済み: §7 FIX検証1 にて `10.7` がエラーとなることを確認。

### 2.5 通貨コードは DOMAIN で一元管理する

```sql
CREATE DOMAIN currency_code AS TEXT CHECK (VALUE ~ '^[A-Z]{3}$');
```

`CHAR(3)` は空白パディングと `bpchar` 比較の癖があるため避け、`TEXT` + 正規表現とした。DOMAIN にすることで全テーブルで検証が統一され、`'jpy'` のような小文字混入を入口で防げる。

> 検証済み: §7 TEST 8。

### 2.6 `securities.currency` と `dividends.currency` は独立させる

銘柄の建値通貨と、配当の受取通貨は一致しないことがある。**米国株を円貨決済で受け取る設定**（SBI証券等で選択可能）では、USD建ての銘柄からJPYで入金される。

したがって `dividends.currency` は `securities.currency` から独立した列とし、コピーもしない。

> **利回り計算への影響**: 「年間配当（JPY）÷ 取得原価（USD × 数量）」のように通貨が食い違うケースが生じる。利回り算出時は必ず基準通貨へ揃えてから除算する必要がある。この換算ロジックは詳細設計で定義する。

### 2.7 削除ポリシー

| 参照 | ポリシー | 理由 |
|---|---|---|
| `accounts` → `users` | `CASCADE` | ユーザ削除時に個人データを残さない |
| `holdings` → `accounts` | `CASCADE` | 口座削除は保有の削除を意味する |
| `dividends` → `accounts` | `CASCADE` | 同上 |
| `holdings` → `securities` | **`RESTRICT`** | 使用中の銘柄をマスタから消せないようにする |
| `dividends` → `securities` | **`RESTRICT`** | 同上。**過去の配当履歴を失わないための防波堤** |
| `price_cache` → `securities` | `CASCADE` | キャッシュは銘柄に従属する |
| `corporate_actions` → `securities` | `CASCADE` | 同上 |

`securities` を共有マスタとしたため、誤って銘柄を削除すると**全ユーザの配当履歴が消える**。`RESTRICT` はこれを構造的に防ぐ。

> 検証済み: §7 TEST 9・TEST 10。保有を削除しても配当履歴が残り、配当が残る銘柄はマスタから削除できないことを確認。

### 2.8 分割は「履歴 + 適用記録」の二段構えとする

`corporate_actions` は分割の事実（銘柄・実施日・比率）を、`corporate_action_applications` は各保有への適用結果（適用前後の数量・単価）を持つ。

**なぜ適用記録が必要か**:

1. **二重適用の防止。** 主キー `(corporate_action_id, holding_id)` により、同じ分割が同じ保有に二度適用されることをDBが拒否する。
2. **誤登録からの復元。** 適用前の値を保持しているため、比率を間違えた場合に元へ戻せる。数量を上書きするだけの設計では復元手段がない。

**代替案（採用せず）**: 保有を書き換えず、参照時に分割履歴を動的に適用して算出する方式。より純粋だが、すべての読み取りクエリが複雑化する。単一ユーザのMVPには過剰と判断した。

> 検証済み: §7 TEST 11・TEST 13。

---

## 3. テーブル定義

### 3.1 `users`

| カラム | 型 | 制約 | 説明 |
|---|---|---|---|
| `id` | `UUID` | PK, default `gen_random_uuid()` | |
| `auth_user_id` | `TEXT` | NOT NULL, UNIQUE | Neon Auth 側のユーザID |
| `email` | `TEXT` | NOT NULL | |
| `display_name` | `TEXT` | | |
| `base_currency` | `currency_code` | NOT NULL, default `'JPY'` | 集計時の基準通貨 |
| `created_at` / `updated_at` | `TIMESTAMPTZ` | NOT NULL | |

### 3.2 `accounts`

| カラム | 型 | 制約 | 説明 |
|---|---|---|---|
| `id` | `UUID` | PK | |
| `user_id` | `UUID` | NOT NULL, FK → `users` CASCADE | |
| `name` | `TEXT` | NOT NULL, 空文字禁止 | 例: 「SBI NISA」 |
| `broker` | `TEXT` | | 証券会社名 |
| `tax_type` | `TEXT` | NOT NULL, CHECK | 下記参照 |
| `sort_order` | `INTEGER` | NOT NULL, default 0 | 表示順 |

`tax_type` の値: `nisa_growth`（NISA成長投資枠） / `nisa_tsumitate`（NISAつみたて投資枠） / `specific`（特定口座） / `general`（一般口座） / `ideco`

制約: `UNIQUE (user_id, name)` / `UNIQUE (id, user_id)`（複合FKターゲット）

### 3.3 `securities`

| カラム | 型 | 制約 | 説明 |
|---|---|---|---|
| `id` | `UUID` | PK | |
| `symbol` | `TEXT` | NOT NULL | 表示用。日本株は証券コード、米国株はティッカー |
| `market` | `TEXT` | NOT NULL | `TSE` / `NASDAQ` / `NYSE` / `ARCA` / `FUND_JP` |
| `quote_symbol` | `TEXT` | | 価格取得用（例: `8058.T`）。NULLなら `symbol` を使用 |
| `name` | `TEXT` | NOT NULL | |
| `name_kana` | `TEXT` | | カナ検索用 |
| `asset_type` | `TEXT` | NOT NULL, CHECK | `stock` / `etf` / `fund` / `reit` |
| `currency` | `currency_code` | NOT NULL | 建値通貨 |
| `is_active` | `BOOLEAN` | NOT NULL, default TRUE | 上場廃止・償還の判別 |

制約: `UNIQUE (symbol, market)`

### 3.4 `holdings`

| カラム | 型 | 制約 | 説明 |
|---|---|---|---|
| `id` | `UUID` | PK | |
| `user_id` | `UUID` | NOT NULL | 非正規化（§2.2） |
| `account_id` | `UUID` | NOT NULL | 複合FK → `accounts (id, user_id)` |
| `security_id` | `UUID` | NOT NULL, FK → `securities` RESTRICT | |
| `quantity` | `NUMERIC(20,5)` | NOT NULL, `> 0`, 整数のみ | §2.4 |
| `avg_cost` | `NUMERIC(20,5)` | NOT NULL, `>= 0` | 通貨は `securities.currency` に従う |
| `note` | `TEXT` | | |

制約: `UNIQUE (account_id, security_id)`

### 3.5 `dividends`

| カラム | 型 | 制約 | 説明 |
|---|---|---|---|
| `id` | `UUID` | PK | |
| `user_id` | `UUID` | NOT NULL | 非正規化 |
| `account_id` | `UUID` | NOT NULL | 複合FK → `accounts (id, user_id)` |
| `security_id` | `UUID` | NOT NULL, FK → `securities` RESTRICT | |
| `pay_date` | `DATE` | NOT NULL | 支払日。年次集計の基準日 |
| `currency` | `currency_code` | NOT NULL | 受取通貨（§2.6） |
| `gross_amount` | `NUMERIC(20,5)` | NOT NULL, `>= 0` | 額面 |
| `net_amount` | `NUMERIC(20,5)` | NOT NULL, `>= 0`, `<= gross_amount` | 実受取額 |
| `foreign_tax` | `NUMERIC(20,5)` | NULL可, `>= 0` | 現地源泉税 |
| `domestic_tax` | `NUMERIC(20,5)` | NULL可, `>= 0` | 国内源泉税 |
| `fx_rate` | `NUMERIC(20,5)` | NULL可, `> 0` | **MVPでは常にNULL**。将来の確定実績用 |
| `note` | `TEXT` | | |

> `holdings` への外部キーを持たない。売却後も配当履歴を保持するため（要件定義書 §4.3 判断1）。

### 3.6 `corporate_actions`

| カラム | 型 | 制約 |
|---|---|---|
| `id` | `UUID` | PK |
| `security_id` | `UUID` | NOT NULL, FK → `securities` CASCADE |
| `action_type` | `TEXT` | NOT NULL, CHECK (`split` / `reverse_split`) |
| `effective_date` | `DATE` | NOT NULL |
| `ratio_before` | `NUMERIC(20,5)` | NOT NULL, `> 0` |
| `ratio_after` | `NUMERIC(20,5)` | NOT NULL, `> 0` |

制約: `UNIQUE (security_id, effective_date, action_type)`

1:2分割 → `ratio_before = 1`, `ratio_after = 2`

### 3.7 `corporate_action_applications`

| カラム | 型 | 制約 |
|---|---|---|
| `corporate_action_id` | `UUID` | PK(複合), FK → `corporate_actions` CASCADE |
| `holding_id` | `UUID` | PK(複合), FK → `holdings` CASCADE |
| `quantity_before` / `quantity_after` | `NUMERIC(20,5)` | NOT NULL |
| `avg_cost_before` / `avg_cost_after` | `NUMERIC(20,5)` | NOT NULL |
| `applied_at` | `TIMESTAMPTZ` | NOT NULL |

### 3.8 `price_cache`

| カラム | 型 | 説明 |
|---|---|---|
| `security_id` | `UUID` | PK, FK → `securities` CASCADE |
| `price` | `NUMERIC(20,5)` | `>= 0` |
| `currency` | `currency_code` | |
| `source` | `TEXT` | 取得元識別子（例: `yahoo`）。プロバイダ差し替え時の判別に使用 |
| `quoted_at` | `TIMESTAMPTZ` | プロバイダが返した価格の時刻 |
| `fetched_at` | `TIMESTAMPTZ` | **取得時刻。1日1回取得の判定に使用** |

`quoted_at` と `fetched_at` を分けている理由: 「いつ取得したか」と「いつ時点の価格か」は別物であり、キャッシュ判定には前者、鮮度表示には後者を使う。

### 3.9 `fx_rate_cache`

| カラム | 型 | 説明 |
|---|---|---|
| `base_currency` | `currency_code` | PK(複合) |
| `quote_currency` | `currency_code` | PK(複合)。`base <> quote` |
| `rate` | `NUMERIC(20,5)` | `> 0` |
| `source` | `TEXT` | |
| `fetched_at` | `TIMESTAMPTZ` | |

---

## 4. インデックス方針

| インデックス | 対象 | 用途 |
|---|---|---|
| `dividends_user_pay_date_idx` | `(user_id, pay_date DESC)` | 配当一覧（支払日降順）、年次集計 |
| `dividends_user_security_idx` | `(user_id, security_id, pay_date DESC)` | 銘柄別の配当履歴 |
| `dividends_account_pay_date_idx` | `(account_id, pay_date DESC)` | 口座別集計 |
| `holdings_user_id_idx` | `(user_id)` | ポートフォリオ一覧 |
| `holdings_security_id_idx` | `(security_id)` | 分割適用時の対象抽出 |
| `securities_symbol_idx` | `(upper(symbol) text_pattern_ops)` | シンボル前方一致検索 |
| `securities_name_trgm_idx` | `GIN (name gin_trgm_ops)` | 銘柄名の部分一致 |
| `securities_name_kana_trgm_idx` | `GIN (name_kana gin_trgm_ops)` | カナ検索 |
| `price_cache_fetched_at_idx` | `(fetched_at)` | 更新対象の抽出 |

### 4.1 `text_pattern_ops` について

シンボルの前方一致（`LIKE '805%'`）は、通常の btree インデックスでは**使われない**。PostgreSQL の標準照合順序では `LIKE` の前方一致を範囲検索へ変換できないためである。`text_pattern_ops` を指定することで範囲条件（`~>=~` / `~<~`）に変換され、インデックスが効く。

> 検証済み: §7 FIX検証3。指定前は Seq Scan、指定後は Index Scan となることを確認。

### 4.2 日本語検索の実測と方針

実データ規模（15,000行）で計測した結果は §7.2 の通り。要点は以下。

- **2文字の日本語クエリではトライグラムインデックスが使われない。** トライグラムは3文字単位で分解するため、2文字では絞り込めない。
- 強制的に使わせると **28ms**、Seq Scan なら **6.5ms** と**インデックスの方が遅い**。プランナの判断は正しい。
- 選択性の高いクエリでは 0.6ms とよく効く。

**結論として、この規模では Seq Scan で十分である。** `pg_bigm` や `PGroonga` といった日本語特化の全文検索拡張は導入しない。最悪ケースでも7ms程度であり、複雑さに見合わない。

トライグラムインデックスは選択性の高いクエリで有効なため残すが、容量（約4.7MB）が問題になる場合は削除してよい。

---

## 5. ユーザ間のデータ分離

要件定義書 §6.4 で「ユーザ間のデータ分離をスキーマレベルで担保する」としている。本設計での実現方法は以下。

### 5.1 採用: 非正規化 `user_id` + 複合FK + アプリ層での必須フィルタ

§2.2 の通り、`holdings` / `dividends` は `user_id` を直接持つため、すべてのクエリが `WHERE user_id = $1` だけでユーザ絞り込みできる。JOIN が不要になることで、**絞り込み忘れの発生確率そのものを下げている**。

複合FKにより、`user_id` と `account_id` の不整合はDBが拒否する。

### 5.2 不採用（現時点）: Row Level Security (RLS)

RLS はより強固だが、Go バックエンドとの組み合わせでは注意点がある。

- 接続プールを共有するため、リクエストごとに `SET LOCAL app.user_id` を発行し、**トランザクション境界を厳密に管理する必要がある**
- 設定漏れがあると「全件見える」か「全件見えない」のどちらかに倒れる
- 単一ユーザのMVPでは効果に対して複雑さが勝る

**一般公開を決定する際に再検討する。** その時点では `user_id` 列が既に全テーブルに存在するため、RLS ポリシーの追加は容易である。

---

## 6. マイグレーション運用

### 6.1 ファイル構成

```
migrations/
  001_init.up.sql     -- スキーマ作成
  001_init.down.sql   -- ロールバック
```

`up` → `down` → `up` の順で実行し、正常に完結することを検証済み。

### 6.2 ツール

Go の標準的な選択肢として `golang-migrate/migrate` または `pressly/goose` を想定する。いずれもファイル名の連番規約が上記と整合する。**詳細設計で確定する。**

### 6.3 Neon のブランチ機能

Neon はデータベースのブランチを作成できるため、マイグレーションの検証は本番ブランチのコピーに対して行える。破壊的変更を含む場合はこの手順を用いる。

---

## 7. 検証結果

PostgreSQL 16.14 上で DDL を適用し、以下を実測した。

### 7.1 制約の動作

| # | 検証内容 | 結果 |
|---|---|---|
| 1 | 同一銘柄を複数口座で保有できる（口座別に単価が異なる） | ✅ 成功 |
| 2 | **他人の口座に自分の `user_id` で保有を作成できない** | ✅ 複合FKが拒否 |
| 3 | 同一口座への同一銘柄の重複登録を拒否 | ✅ UNIQUE が拒否 |
| 4 | **小数の数量を拒否（丸めない）** | ✅ CHECK が拒否 |
| 5 | NISA口座の配当（額面 = 手取り） | ✅ 成功 |
| 6 | 米国株の二段課税・小数5桁の保持 | ✅ `12.34567` が精度を保って格納 |
| 7 | 手取りが額面を超える記録を拒否 | ✅ CHECK が拒否 |
| 8 | 不正な通貨コード（`jpy`）を拒否 | ✅ DOMAIN が拒否 |
| 9 | **保有を削除しても配当履歴が残る（売却シナリオ）** | ✅ 履歴が保持された |
| 10 | 配当が存在する銘柄をマスタから削除できない | ✅ RESTRICT が拒否 |
| 11 | 同一の分割を重複登録できない | ✅ UNIQUE が拒否 |
| 12 | 分割の適用と適用記録の作成 | ✅ 数量2倍・単価1/2に更新 |
| 13 | 同じ分割の二重適用を拒否 | ✅ 複合PKが拒否 |
| 15 | ユーザ削除時の連鎖削除（銘柄マスタは残る） | ✅ 想定通り |

### 7.2 銘柄検索の性能（15,002行）

| クエリ | プラン | 実行時間 |
|---|---|---|
| `name ILIKE '%三菱%'`（2文字） | Seq Scan | 6.5 ms |
| `name ILIKE '%三菱%'`（インデックス強制） | Bitmap Index Scan | **28.3 ms** |
| `name ILIKE '%商事1234%'`（選択性高） | Bitmap Index Scan | 0.6 ms |
| `upper(symbol) LIKE '805%'` | Index Scan | 0.03 ms |

テーブル全体 9.7 MB、うちトライグラムインデックス 4.7 MB。

---

## 8. 未決事項

詳細設計で確定を要する項目。

| # | 項目 | 備考 |
|---|---|---|
| 1 | **利回り計算における通貨換算ロジック** | §2.6 の通り、配当通貨と建値通貨が異なる場合の扱い |
| 2 | マイグレーションツールの選定 | `golang-migrate` / `goose` |
| 3 | 価格キャッシュの有効性判定の実装方式 | 要件定義書 F-08 方式A（経過時間24h）を採用予定 |
| 4 | 銘柄マスタ初期投入のバッチ設計 | JPX月次CSVの取り込み |
| 5 | `market` の値の正式な列挙 | 現在は自由文字列。CHECK 制約を張るかを判断 |
| 6 | 非整数比率の分割（1:1.5等）で生じる端数の扱い | 実際は現金交付されるが、本設計では表現できない |
| 7 | 一般公開時の RLS 導入 | §5.2 |
