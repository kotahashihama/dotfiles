---
trigger: model_decision
description: "パッケージのスクリプトは run を省いて書く"
---

# パッケージのスクリプトは run を省いて書く

`package.json` のスクリプトを呼ぶコマンドは、`pnpm run lint` ではなく `pnpm lint` と書いてください。
README・規約ドキュメント・PR 本文・会話での報告、こちらが書くものすべてが対象です。
これは全プロジェクト共通の規約です。

```
❌ pnpm run lint / pnpm run type-check
✅ pnpm lint / pnpm type-check
```

## run を残すもの

**パッケージマネージャの組み込みのコマンドと同じ名前のスクリプトは、`run` を省くと別のコマンドが動きます。**

| スクリプト名の例 | `run` を省くと動くもの |
| --- | --- |
| `rm` / `remove` | 依存の削除 |
| `install` / `update` / `link` | 依存の操作 |
| `env` / `init` | Node.js のバージョン管理、`package.json` の作成 |

判定は「 `pnpm <名前>` が、そのパッケージマネージャの組み込みのコマンドに当たるか」。当たるなら `run` を残す。組み込みのコマンドの一覧は使っているバージョンのヘルプ（ `pnpm help` ）で確かめる。

## 対象外

- 既存の文書を関係ない箇所まで書き換えること。直すのは、自分が書く行と、依頼の範囲で触る行だけ（ `scope_changes_to_the_issue.md` ）
- npm。`npm run <名前>` の `run` は、`test`・`start` などを除いて省けない

## なぜ

- 短く書ける。読む側もコマンドの本体（スクリプト名）だけを見ればよい
- 組み込みのコマンドと名前が重なる場合だけ例外を置けば、省いた形で困ることはない

## 関連

- `write_for_installed_versions.md` （入っているバージョンで書く）: 組み込みのコマンドの一覧はバージョンで変わるので、確かめる先はあちらと同じく手元のバージョン
