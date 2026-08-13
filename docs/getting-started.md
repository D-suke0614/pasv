# Pasv 技術スタックと着手ガイド

- **文書バージョン**: 1.1
- **作成日**: 2026-08-12
- **最終更新**: 2026-08-12
- **前提**: Next.js の実務経験あり / Go・Postgres・GCP・Docker はほぼ未経験
- **この文書の位置づけ**: ロードマップ v1.0 §9「進め方の推奨」を**差し替える**

### 更新履歴

| Ver | 内容 |
|---|---|
| 1.0 | 初版（技術スタックと着手ステップ） |
| 1.1 | フロントエンド構成を確定（CSS Modules + Base UI、BFF を挟まない直接呼び構成） |

---

## 1. 進め方の原則（ロードマップからの変更）

### 1.1 何を変えたか

ロードマップ v1.0 では「Phase 0 の S1（Neon Auth の JWT を Go で検証）から着手する」と推奨した。**これを撤回する。**

**撤回する理由**: Go を書いたことがない状態で JWKS の取得・EdDSA 署名検証・トークンリフレッシュに取り組むと、問題が起きたときに「Go の文法の問題か、認証設定の問題か、ライブラリの使い方の問題か」を切り分けられない。未知が3つ同時に存在する状態でのデバッグは、経験者でも消耗する。

経験者にとっては「リスクの高いものから潰す」が正しい。しかし**初学者にとっては「未知の数が少ないものから」が正しい**。両者は同じ原則の別の側面であり、どちらを取るかは前提知識で決まる。

**撤回できる理由**: 調査の結果、Neon Auth は JWT プラグインを標準提供し、JWKS 検証パターンは Go を含む任意の言語で成立することが公式ドキュメントで確認できた。当初 S1 を最優先にした理由は「成立するか分からない」という不確実性だったが、それは既に解消している。後回しにしても手戻りリスクは低い。

### 1.2 新しい原則

**原則1: 一度に増やす未知は1つだけ**

各ステップで新しく学ぶことを1つに限定する。「Go を書く」と「Cloud Run にデプロイする」を同時にやらない。

**原則2: 認証とデプロイを後ろに置く**

開発の大半をローカルで、認証なしで進める。ユーザIDは固定値で埋めておけばよい。単一ユーザの個人アプリなので、認証は最後に足しても設計は壊れない（`user_id` は既に全テーブルにある）。

**原則3: 動くものを常に手元に置く**

各ステップの完了条件を「目に見えて動く」状態で定義する。理解が曖昧なまま進むと、後で崩れる。

---

## 2. 技術スタック

### 2.1 全体構成

| レイヤ | 採用 | バージョン |
|---|---|---|
| フロントエンド | Next.js (App Router) + TypeScript | 最新安定版 |
| バックエンド | Go | 1.26.x |
| DB | PostgreSQL | 16（ローカル） / Neon（本番） |
| 認証 | Neon Auth (Managed Better Auth) | — |
| ホスティング | Vercel / Google Cloud Run | — |

### 2.2 バックエンド（Go）

| 用途 | 採用 | 選定理由 |
|---|---|---|
| ルーティング | **標準ライブラリ `net/http`** | Go 1.22 以降、`"GET /accounts/{id}"` のようなメソッド+パターン指定が標準で書けるようになった。フレームワークを覚える前に Go 自体を覚えられる |
| DB ドライバ | **`jackc/pgx` v5** | Postgres 専用ドライバのデファクト。`database/sql` 経由より型の扱いが素直 |
| クエリ | **`sqlc`** | SQL を書くと型付きの Go コードを生成する。ORM ではない |
| マイグレーション | **`pressly/goose`** | 設定が少なく、Go コードへの埋め込みも可能 |
| 10進数 | **`shopspring/decimal`** | 金額計算に必須（§5.1 参照） |
| ログ | 標準ライブラリ `log/slog` | 構造化ログが標準で使える。Cloud Run のログ表示と相性が良い |
| 設定 | `os.Getenv` + 自前の struct | ライブラリ不要 |
| テスト | 標準ライブラリ `testing` | |

#### ルーティングに Gin / Echo を使わない理由

Gin や Echo は人気だが、独自の `Context` 型や書き方を持つ。初学者が最初に使うと、**「Go の書き方」ではなく「Gin の書き方」を覚えてしまう**。標準ライブラリの `http.Handler` インターフェースは Go の設計思想そのものであり、ここを理解するとフレームワークの中身も読めるようになる。

ミドルウェアの記述が煩雑になってきたら `go-chi/chi` を検討する。chi は `http.Handler` 互換なので、標準ライブラリで書いたコードをそのまま使える。**この移行しやすさが chi を推す理由**であり、Gin にはこの性質がない。

#### ORM（GORM）を使わない理由

1. **既に丁寧に設計したスキーマがある。** ORM は「Go の構造体からテーブルを生成する」方向に強く、逆方向は得意でない。複合外部キー・DOMAIN・CHECK 制約といった作り込みは ORM の表現力を超える。
2. **生成される SQL が見えない。** 学習目的に反する。
3. **sqlc なら SQL を書く力も同時に身につく。**

sqlc は「`.sql` ファイルにクエリを書く → コマンドを実行 → 型付き Go 関数が生成される」という流れで動く。SQL の誤りはコード生成時に検出される。

### 2.3 フロントエンド（Next.js）

| 用途 | 採用 |
|---|---|
| フレームワーク | Next.js (App Router) + TypeScript |
| スタイル | **CSS Modules** |
| UIコンポーネント | **Base UI**（ヘッドレス）+ 自前コンポーネント |
| データ取得 | TanStack Query (React Query) |
| フォーム | React Hook Form + Zod |
| グラフ | Recharts |

#### なぜ shadcn/ui ではなく Base UI か

**shadcn/ui は Tailwind CSS を前提としている。** shadcn/ui のコンポーネントは中身が Tailwind のクラス文字列そのものであり、CSS Modules で使うには全コンポーネントを書き直すことになる。実質的に「CSS Modules を採用する = shadcn/ui は採用できない」という関係にある。

ただし shadcn/ui の正体は **「ヘッドレスUIライブラリ + Tailwind によるスタイル + コピペ配布」** である。スタイル層だけ CSS Modules に差し替えれば、同じ設計思想がそのまま成立する。したがって**その下層にあるヘッドレスライブラリを直接使う**のが素直な選択となる。

#### なぜ Radix UI ではなく Base UI か

ヘッドレスUIの勢力図は2025年末から2026年にかけて変化している。

- Radix UI は WorkOS に買収され、一部コンポーネントの更新速度が低下した。**特に Combobox とマルチセレクトの遅れが指摘されている**
- Base UI は MUI チーム（および Radix を作った技術者の一部）が専任で開発し、2025年12月に v1.0 安定版へ到達した
- 2026年7月、shadcn/ui は新規プロジェクトの既定を Base UI に変更した（Radix も引き続きサポート）

**決め手は Combobox である。** Base UI は Combobox とマルチセレクトを標準で持つが、Radix は持たない。本アプリでは銘柄検索のオートコンプリートが**自前実装の難度が最も高いコンポーネント**であるため、この差が直接効く。

#### 自前で作るもの / Base UI に任せるもの

| コンポーネント | 方針 | 理由 |
|---|---|---|
| Button / Input / Card / Table / Badge | **自前** | CSS Modules で素直に書ける。作った方が速い |
| **Combobox**（銘柄検索） | **Base UI** | キーボード操作・ARIA・フォーカス管理・絞り込みの自前実装は高コスト |
| Dialog（登録フォーム） | Base UI | フォーカストラップの正しい実装は難しい |
| Select（口座・税制区分） | Base UI | キーボード操作とARIA |
| Tabs / Dropdown | Base UI | |
| DatePicker（支払日） | 保留 | まず `<input type="date">` で足りるか確認してから判断する |

Base UI はヘッドレスであるため、**スタイルは100% CSS Modules で記述できる。Tailwind は一切不要。**

> shadcn/ui のコンポーネント実装は公開されているため、**構造の参考資料としては引き続き有用**である。スタイル部分を CSS Modules に読み替えて使うとよい。

### 2.3.1 API 呼び出しの構成（BFF は挟まない）

**ブラウザから Go API を直接呼ぶ。** Next.js は静的なフロントエンドとして動作し、リクエストの中継は行わない。

| | **直接呼び（採用）** | BFF経由（不採用） |
|---|---|---|
| CORS | 必要 | 不要（同一オリジン） |
| トークンの保持 | JS で保持（15分） | httpOnly Cookie のまま |
| ホップ数 | 1 | 2 |
| **コールドスタート** | Cloud Run + Neon | **Vercel Function + Cloud Run + Neon の三重** |
| コード量 | 少 | 多 |

**決め手はコールドスタートである。** 既に2〜3秒を許容している状況で、Vercel Function の起動をもう一段重ねるのは割に合わない。CORS は Step 4 で一度設定すれば以降は発生しない。

なお Neon Auth が JWT プラグインを提供しているのは、まさに**フロントエンドとバックエンドのドメインが分かれる構成のため**であり、直接呼びは想定された使い方である。

### 2.3.2 TanStack Query と tRPC の関係

**両者は別物である。**

- **TanStack Query**（旧 React Query）— 非同期データのキャッシュ・再取得・ローディング状態を管理するライブラリ。**通信手段もバックエンドの言語も問わない**
- **tRPC** — TypeScript のクライアントとサーバの間で型を共有する仕組み。サーバのコードから型定義を直接インポートすることで実現している

混同されやすいのは、**tRPC が内部で TanStack Query を利用している**ためである。

**tRPC は本プロジェクトでは使用できない。** バックエンドが Go であるため、共有すべき TypeScript の型定義が存在しない。tRPC は「両端が TypeScript」であることが絶対条件である。

**TanStack Query を採用する理由**: 別ドメインの Go API を呼ぶ構成のため、Server Components によるサーバ側データ取得の利点が活きにくい。クライアント側からの取得が主となるので、キャッシュ・再取得・ローディング状態の管理を任せられる。

#### 型安全性の確保（将来）

tRPC の代替として、**OpenAPI 仕様を単一の情報源とし、両端のコードを生成する**手段がある。

- TypeScript 側: `openapi-typescript` などで型を生成
- Go 側: `oapi-codegen` などでサーバのスタブを生成

**ただし初手では導入しない。** まず手書きの型で進め、エンドポイントが増えて同期が煩雑になった時点で検討する。

### 2.4 ローカル開発環境

| 用途 | 採用 | 備考 |
|---|---|---|
| ローカルDB | Docker Compose で Postgres 16 | **Go はコンテナに入れない**（§2.5） |
| ホットリロード | `air`（任意） | 無くても `go run` で足りる |
| タスク実行 | `Makefile` または `Taskfile` | |

#### Go をコンテナに入れない理由

開発中は Go をホストマシンで直接動かす。コンテナに入れると、ホットリロード・デバッガ接続・依存関係の追加のたびにコンテナの再ビルドが挟まり、**学習中の試行錯誤のテンポが著しく落ちる**。

コンテナ化はデプロイ時に必要になるが、それは Step 5 で扱えばよい。Docker はローカル Postgres を動かす用途に限定する。

### 2.5 デプロイ

| 対象 | 方法 |
|---|---|
| フロント | Vercel（GitHub 連携で自動デプロイ） |
| API | Cloud Run |
| DB | Neon |

**Cloud Run へのデプロイは、最初は `gcloud run deploy --source .` を使う。** Dockerfile を書かずに、ソースコードから自動でコンテナを組み立ててくれる（Buildpacks）。Docker 未経験なら、まずこれで「デプロイできた」状態に到達する方がよい。

イメージサイズや起動時間を詰めたくなった段階で、Dockerfile を書く方式に移行する。Go はマルチステージビルドで数十MBのイメージにできるため、コールドスタートに効く。

### 2.6 リポジトリ構成

**モノレポ（単一リポジトリ）を採用する。**

#### 採用理由

**最大の理由はアトミックなコミットである。** API のレスポンス形式を変更する際、Go 側とフロントエンド側を1つのコミットにまとめられる。リポジトリを分けると「API は変更されたがフロントエンドが追随していない」という中間状態が履歴に残り、後から `git bisect` で問題を追う際に破綻する。個人開発では特に、片方だけ修正して中断するケースが起きやすい。

副次的な利点として、README・Issue・ブランチ運用が一箇所にまとまる。

#### 【重要】モノレポツールは導入しない

「モノレポ」という語から Turborepo・Nx・pnpm workspaces を連想しがちだが、**本プロジェクトではいずれも不要である。**

これらは「複数の JavaScript パッケージが相互に依存する」状況を解決するツールである。本プロジェクトは `web/` が TypeScript、`api/` が Go であり、**共有する npm パッケージが存在しない**。したがって「1つの Git リポジトリに2つの独立したディレクトリがある」だけの構成で足りる。

ツールを導入すると、その設定を学習するコストがそのまま無駄になる。

```
pasv/
├── api/                          # Go バックエンド
│   ├── cmd/server/main.go        # エントリポイント
│   ├── internal/
│   │   ├── config/               # 環境変数の読み込み
│   │   ├── db/                   # sqlc が生成するコード
│   │   ├── handler/              # HTTPハンドラ
│   │   ├── middleware/           # 認証など
│   │   └── service/              # 業務ロジック（利回り計算など）
│   ├── migrations/               # goose 用のマイグレーション
│   │   └── 001_init.sql
│   ├── query/                    # sqlc が読む .sql ファイル
│   ├── sqlc.yaml
│   └── go.mod
├── web/                          # Next.js フロントエンド
│   ├── app/                      # App Router
│   ├── components/
│   │   ├── ui/                   # 自前の基本コンポーネント（Button, Input ...）
│   │   │   └── Button/
│   │   │       ├── Button.tsx
│   │   │       └── Button.module.css
│   │   └── feature/              # 画面固有のコンポーネント
│   ├── lib/
│   │   ├── api.ts                # Go API のクライアント（トークン付与）
│   │   └── auth.ts               # Neon Auth のクライアント
│   └── styles/
│       └── tokens.css            # 色・余白・タイポグラフィの CSS 変数
├── compose.yaml                  # ローカル Postgres
└── README.md
```

> **注意**: 上記は最終形である。**最初からこの構造を作らないこと。** `cmd/server/main.go` の1ファイルから始めて、大きくなって不便を感じた時点で分割する。空のディレクトリを先に作ると、どこに何を書くべきか分からなくなって手が止まる。

#### モノレポ構成での注意点

一つのリポジトリに2つの言語が同居することで、以下が必要になる。**いずれも一度設定すれば終わる。**

**1. `go.mod` はリポジトリ直下ではなく `api/` に置く**

```bash
cd api
go mod init github.com/<ユーザ名>/pasv/api
```

リポジトリ直下に置くと、Go のツールがリポジトリ全体をモジュールとして扱い、`web/` の存在が混乱の元になる。

**2. エディタは Go 側を別ウィンドウで開くか、マルチルートワークスペースにする**

VS Code の Go 拡張（gopls）は、Go モジュールがワークスペースのルートにある前提で動作すると安定する。リポジトリ直下を開くと補完や定義ジャンプが効かないことがある。`api/` を単独で開くか、`.code-workspace` ファイルで `web/` と `api/` を別ルートとして登録する。

**3. Vercel は Root Directory に `web/` を指定する**

指定しないとリポジトリ直下をビルドしようとして失敗する。

さらに **Ignored Build Step** を設定すると、`api/` だけを変更したコミットで無駄なビルドが走らなくなる。Root Directory が `web/` に設定されていれば、以下のコマンドで判定できる（終了コード0でビルドをスキップ）。

```bash
git diff --quiet HEAD^ HEAD ./
```

> Vercel の設定項目名は変更される可能性があるため、実際の設定時に公式ドキュメントを確認すること。

**4. Cloud Run へのデプロイは `api/` を指定する**

```bash
gcloud run deploy pasv-api --source ./api
```

`api/.gcloudignore` を置いて、不要なファイルがアップロードされないようにする。

**5. `.gitignore` は Go と Node の両方をカバーする**

```gitignore
# Go
/api/bin/
/api/tmp/

# Node
/web/node_modules/
/web/.next/

# 共通
.env
.env.local
```

環境変数ファイルは `web/` と `api/` で別々に持つ。共通化しようとしない方がよい。

---

## 3. 着手ステップ

各ステップは「新しい未知を1つだけ増やす」ように並べている。**順番を入れ替えないこと。**

### Step 0 — Go の基礎（10–15h）

**やること**: [A Tour of Go](https://go.dev/tour/) を一周する。

**重点的に理解すべきもの**:
- 変数宣言と型
- 構造体（struct）とメソッド
- **エラーハンドリング（`if err != nil`）** ← Go で最も頻出するパターン
- インターフェース
- スライスとマップ
- ポインタ（`*` と `&`）

**後回しでよいもの**: goroutine、channel、select。本アプリでは当面使わない。並行処理は Go の花形だが、**今それを学ぶと未知が増えるだけ**である。

**完了条件**: 他人の Go コードを読んで、何をしているか大筋が追える。

---

### Step 1 — ローカルで HTTP サーバを立てる（3–5h）

**新しい未知**: Go で Web サーバを書くこと

```go
package main

import (
	"encoding/json"
	"log"
	"net/http"
)

type healthResponse struct {
	Status string `json:"status"`
}

func main() {
	mux := http.NewServeMux()

	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(healthResponse{Status: "ok"})
	})

	log.Println("listening on :8080")
	if err := http.ListenAndServe(":8080", mux); err != nil {
		log.Fatal(err)
	}
}
```

**完了条件**: `curl localhost:8080/health` で `{"status":"ok"}` が返る。

---

### Step 2 — ローカルに Postgres を立てる（3–5h）

**新しい未知**: Docker Compose と Postgres

```yaml
# compose.yaml
services:
  db:
    image: postgres:16
    environment:
      POSTGRES_USER: pasv
      POSTGRES_PASSWORD: pasv
      POSTGRES_DB: pasv
    ports:
      - "5432:5432"
    volumes:
      - pgdata:/var/lib/postgresql/data

volumes:
  pgdata:
```

`docker compose up -d` で起動し、`migrations/001_init.up.sql`（作成済み）を適用する。

**完了条件**: `psql` で接続し、`\dt` で9つのテーブルが見える。

---

### Step 3 — Go から Postgres を読む（8–12h）

**新しい未知**: pgx と sqlc

**このステップが最初の山場である。** ここで焦らないこと。

やること:
1. `sqlc` をインストールし、`sqlc.yaml` を設定する
2. `query/accounts.sql` に口座一覧を取得する SQL を書く
3. `sqlc generate` で Go コードを生成する
4. `GET /api/accounts` から呼び出して JSON を返す
5. テストデータは `psql` で直接 INSERT してよい

**重要な設定**: sqlc が `NUMERIC` 型をどう扱うかを設定する（§5.1 参照）。**ここを最初に正しくしておかないと、後で金額計算が壊れる。**

**完了条件**: `curl localhost:8080/api/accounts` が、DB に入れた実データを返す。

---

### Step 4 — Next.js から Go API を呼ぶ（4–6h）

**新しい未知**: CORS

Next.js（`localhost:3000`）から Go API（`localhost:8080`）を呼ぶと、オリジンが異なるためブラウザにブロックされる。Go 側で CORS ヘッダを返すミドルウェアを書く。

**完了条件**: ブラウザに口座一覧が表示される。

> この時点で、**ローカル完結・認証なしの縦串が通った**状態になる。以降の CRUD 実装はすべてこのパターンの繰り返しである。

---

### Step 5 — 本番にデプロイする（10–15h）

**新しい未知**: Neon、Cloud Run、環境変数管理

**認証はまだ実装しない。** ユーザIDは固定値で埋めておく。

やること:
1. Neon プロジェクトを作成し、マイグレーションを適用
2. `gcloud run deploy --source .` で API をデプロイ
3. Vercel にフロントをデプロイ
4. 環境変数（DB接続文字列、APIのURL）を設定
5. 本番の CORS 設定

**Cloud Run での注意点**:
- **ポートは環境変数 `PORT` から読む。** 固定値の `:8080` を書いたままだと起動しない
- **`0.0.0.0` でリッスンする。** `localhost` だと外部から到達できない

```go
port := os.Getenv("PORT")
if port == "" {
	port = "8080"
}
http.ListenAndServe("0.0.0.0:"+port, mux)
```

**完了条件**: 本番URLで口座一覧が表示される。コールドスタート時間を実測する。

---

### Step 6 — 認証を入れる（8–12h）

**新しい未知**: Neon Auth、JWT 検証

ここで初めてロードマップの S1 に相当する作業を行う。この時点では Go・Cloud Run・Neon がすべて既知になっているため、**問題が起きても切り分けられる**。

やること:
1. Next.js に Neon Auth を導入、Google ログイン
2. トークンを取得し、`Authorization: Bearer` ヘッダで API に送る
3. Go 側で JWKS を取得して JWT を検証するミドルウェアを書く
4. 検証済みの `sub` から `users` を UPSERT し、以降の処理に `user_id` を渡す
5. 固定値で埋めていたユーザIDを置き換える

**注意点**:
- 署名方式は **EdDSA（Ed25519）**。JWKS のパースには `lestrrat-go/jwx` などが必要
- トークンの有効期間は **15分**。フロント側にリフレッシュ処理が要る
- JWKS の公開鍵は**キャッシュする**。毎リクエスト取得しない

**完了条件**: ログインしたユーザのデータだけが見える。

---

### Step 7 以降

ここから先はロードマップ v1.0 の Phase 2 以降に合流する。同じパターンの繰り返しになるため、速度が上がる。

---

## 4. ステップと工数の対応

| Step | 内容 | 工数 | ロードマップ上の位置 |
|---|---|---|---|
| 0 | Go の基礎 | 10–15h | （追加） |
| 1 | HTTP サーバ | 3–5h | Phase 1 |
| 2 | ローカル Postgres | 3–5h | Phase 1 |
| 3 | Go から DB を読む | 8–12h | Phase 1 |
| 4 | Next.js から API を呼ぶ | 4–6h | Phase 1 |
| 5 | デプロイ | 10–15h | Phase 1 |
| 6 | 認証 | 8–12h | Phase 0 S1 相当 |
| **小計** | | **46–70h** | Phase 0 + Phase 1 相当 |

ロードマップ v1.0 では Phase 0 + Phase 1 を 25–40h と見積もっていたが、**Go の学習コストを含めると 46–70h が現実的**である。全体では 150–210h、週8時間で約5〜6ヶ月となる。

---

## 5. つまずきポイントの予告

### 5.1 【最重要】金額を `float64` で扱わない

**本アプリで最も危険な落とし穴。**

DB スキーマでは金額をすべて `NUMERIC` にした（浮動小数点の誤差を避けるため）。しかし Go 側で `float64` として受け取ってしまうと、**その努力が無意味になる**。

対策として、`shopspring/decimal` を使い、sqlc の設定で `NUMERIC` をこの型にマッピングする。

```yaml
# sqlc.yaml（抜粋）
overrides:
  - db_type: "pg_catalog.numeric"
    go_type: "github.com/shopspring/decimal.Decimal"
  - db_type: "pg_catalog.numeric"
    nullable: true
    go_type: "github.com/shopspring/decimal.NullDecimal"
```

**Step 3 の時点でこれを設定すること。** 後から直すと、金額を扱うすべてのコードに影響する。

### 5.2 Go のエラーハンドリングは冗長で正常

```go
row, err := queries.GetAccount(ctx, id)
if err != nil {
    return nil, err
}
```

このパターンが延々と続く。他言語の例外処理に慣れていると冗長に感じるが、**Go ではこれが正しい書き方**である。省略しようとしてはいけない。

### 5.3 パッケージの循環参照

Go は循環参照をコンパイルエラーにする。`handler` が `service` を、`service` が `db` を参照する**一方向の依存**を保つ。逆向きの参照が必要になったら、設計を見直す合図である。

### 5.4 CORS

Step 4 で必ず躓く。エラーメッセージがブラウザのコンソールにしか出ないため、API 側のログを見ても分からない。**ブラウザの開発者ツールを見ること。**

### 5.5 CSS Modules ではデザイントークンを先に決める

Tailwind を使わない場合、色・余白・フォントサイズの一貫性は**自分で担保する必要がある**。場当たりに `#3b82f6` のような値を各ファイルへ書くと、後で統一が効かなくなる。

`styles/tokens.css` に CSS 変数として定義し、各 `.module.css` からはそれを参照する。

**Pasv のデザイン方針はモノトーン基調 + アクセント1色**（README「名前について」参照）。色数を絞るのは美意識の問題であると同時に、**デザイナー無しで破綻させないための実務的な制約**である。

```css
/* styles/tokens.css */
:root {
  /* 面（モノトーン） */
  --color-bg:        #0b0c0e;
  --color-surface:   #16181c;
  --color-border:    #2a2d33;

  /* 文字 */
  --color-text:      #e8eaed;
  --color-text-mute: #9aa0a6;

  /* アクセント：1色のみ */
  --color-accent:    #3ddc84;

  /* 数値の増減（アクセントを兼ねる） */
  --color-positive:  var(--color-accent);   /* 増配・プラス利回り */
  --color-negative:  #ff6b6b;               /* 減配・マイナス */

  /* 余白 */
  --space-1: 4px;
  --space-2: 8px;
  --space-3: 16px;
  --space-4: 24px;
  --space-5: 40px;

  --radius: 6px;
}
```

**最初に10〜15個決めておけば十分。** 足りなくなったら足す。

#### 【重要】数値には等幅の字形を使う

本アプリは金額と利回りが一覧に並ぶ。**通常のフォントは数字ごとに字幅が異なるため、桁が揃わず読みにくい。**

```css
.amount {
  font-variant-numeric: tabular-nums;
  text-align: right;
}
```

`tabular-nums` を指定すると、同じフォントのまま数字の字幅が揃う。金額は右揃えにする。**この2行だけで、表の読みやすさが大きく変わる。** 「数値の読みやすさを優先する」という方針を最も安く実現できる箇所である。

#### ダークとライトの切り替え

上記はダーク基調のトークンである。ライトモードにも対応する場合、値だけを差し替える。

```css
@media (prefers-color-scheme: light) {
  :root {
    --color-bg:        #ffffff;
    --color-surface:   #f5f6f7;
    --color-border:    #e0e2e5;
    --color-text:      #1a1a1a;
    --color-text-mute: #6b7075;
    --color-accent:    #17a35c;   /* 明るい背景ではネオン系は眩しいため彩度を下げる */
  }
}
```

**セマンティックな変数名（`--color-bg` など）にしておけば、コンポーネント側の CSS は一切変更不要になる。** 逆に `--color-dark-gray` のような見た目由来の名前を付けると、この切り替えができなくなる。

> MVP ではどちらか一方だけ実装してよい。ただし**変数名は最初からセマンティックにしておくこと。**

### 5.6 Cloud Run のコールドスタート

初回アクセスが遅いのは仕様である（要件定義書 §6.2 で許容済み）。**バグだと思って調査に時間を使わないこと。**

---

## 6. 判断に迷ったときの指針

**「今つまずいているのは Go の問題か、それ以外か」を常に切り分ける。**

Go の問題なら、それは学習の本体なので時間をかける価値がある。Go 以外（デプロイ設定、CORS、環境変数）でつまずいているなら、それは今回の学習目的ではないので、動く設定を見つけたら深追いせず先へ進んでよい。

**Step 3 で 20時間以上つまずいたら、方針転換を検討する。**

その場合の代替案: いったん Next.js の Route Handler で API を作り、アプリを完成させる。その後、動いている API を Go で書き直す。**仕様が完全に分かっている状態で書き直す**ため、純粋に Go の学習だけに集中できる。遠回りに見えるが、途中で頓挫するよりはるかによい。
