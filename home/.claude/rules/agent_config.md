---
paths:
  - "**/AGENTS.md"
  - "**/CLAUDE.md"
  - "**/.claude/rules/**"
  - "**/.claude/skills/**"
  - "**/.agents/**"
trigger: model_decision
description: "エージェントの設定は Claude Code に置き、ほかのエージェントへ渡す"
globs: "**/AGENTS.md, **/CLAUDE.md, **/.claude/rules/**, **/.claude/skills/**, **/.agents/**"
---

# エージェントの設定は Claude Code に置き、ほかのエージェントへ渡す

指示は `AGENTS.md` だけに書き、`CLAUDE.md` は置きません。ルールとスキルの実体は Claude Code が読む場所に置き、Codex と Antigravity にも同じものを使わせてください。ルールとスキルはシンボリックリンクで渡し、足すたびに張り直さなくて済む形（フォルダ単位のリンクか、自動で張るスクリプト）にします。ルールを読む仕組みが無い Codex にだけは、`AGENTS.md` の指示で読みに行かせます。
これは全プロジェクト共通の規約です。

**実体を2か所に持たない。** 写しを置くと片方だけ直されて食い違い、どちらが正しいか決められなくなります。

## 置き場

リポジトリでは次の形にします。

| 種類 | 実体 | リンク |
| --- | --- | --- |
| 指示 | `AGENTS.md` | 張らない。`CLAUDE.md` は置かない（下記） |
| ルール | `.claude/rules/<主題>.md` | `.agents/rules` → `../.claude/rules`（フォルダ単位。フロントマターは下記「ルールのフロントマター」） |
| スキル | `.claude/skills/<名前>/` | `.agents/skills` → `../.claude/skills`（フォルダ単位） |

フォルダ単位でリンクするので、ルールやスキルを `.claude/` に足せば、張り足さなくても `.agents/` から見えます。Antigravity と Codex がフォルダのリンクを辿ることは確かめてあります（Antigravity は実機で、Codex はスキルの走査が `follow_directory_symlinks: true` であることをソースで）。

グローバル（dotfiles の `home/` と `private/` ）での置き場は次のとおりです。

| 読む側 | 読む場所 | 置くもの |
| --- | --- | --- |
| Claude Code | `~/.claude/AGENTS.md`・`~/.claude/rules/`・`~/.claude/skills/` | `AGENTS.md` は実体。ルールとスキルは `home/` と `private/` の各ファイルへのリンク |
| Antigravity | `~/.gemini/GEMINI.md`・`~/.gemini/config/rules`・`~/.agents/skills/` | `AGENTS.md` へのリンク・`~/.claude/rules` へのリンク1本・各スキルへのリンク（ `~/.agents/skills/` を読むのは CLI とアプリ。IDE は `~/.gemini/config/skills/` しか読まないので、IDE ではグローバルのスキルは使えない） |
| Codex | `~/.codex/AGENTS.md`・`~/.agents/skills/` | `AGENTS.md` へのリンク・各スキルへのリンク。ルールは `AGENTS.md` の指示で `~/.claude/rules/` を開かせる |

グローバルのリンクは dotfiles の `scripts/link_agent_assets.sh` が張ります。足りないリンクを張り、先の消えたリンクを外し、何度流しても同じ結果になります。dotfiles のコミット・マージ・チェックアウトのあとに git のフック（ `scripts/git-hooks/post-*` ）がこのスクリプトを流すので、ルールやスキルを足して dotfiles にコミットすれば、手で張らなくても各エージェントへ渡ります。

編集するのは実体だけです。リンクの側からは編集しません。

リポジトリで初めて張るときは、次のように張ります。

```bash
mkdir -p .agents
ln -s ../.claude/rules .agents/rules
ln -s ../.claude/skills .agents/skills
```

**`CLAUDE.md` はリンクも含めて置かない。** Claude Code は作業ディレクトリとその上の階層にある `AGENTS.md` と `.claude/AGENTS.md` を読みます。ただし同じ範囲に `CLAUDE.md` があると、`AGENTS.md` は読まれません。

グローバルの指示はこの仕組みで読ませます。ユーザー単位の `AGENTS.md` の置き場は無いので、ホームの下で開いたセッションから見て上の階層にあたる `~/.claude/AGENTS.md` を読ませる。リポジトリに `CLAUDE.md` があっても両方が読まれるよう、`settings.json` で `cc-plugin-agents-md@builtin` の `instructionFiles` を `claude-md-and-agents-md` にします。`~/.claude/AGENTS.md` は、ホームの外で開いたセッションでは読まれません。

### ルールのフロントマター

ルールには Claude Code 用と Antigravity 用の欄を両方書きます。どちらも相手の欄は読み飛ばします。

```yaml
---
paths:
  - "apps/web/src/ui/**"
trigger: model_decision
description: "画面（apps/web/src/ui/）を足す・直すときの決めごと"
globs: "**/apps/web/src/ui/**"
---
```

| 欄 | 読む側 | 書き方 |
| --- | --- | --- |
| `paths` | Claude Code | リポジトリ直下からの相対パスの配列 |
| `trigger` | Antigravity | 必須。無いと、そのルールは黙って捨てられる。`paths` 付きのルールも `model_decision` にする（下記） |
| `description` | Antigravity | `model_decision` では必須。Antigravity のルールの一覧に、パスと並んで出る |
| `globs` | Antigravity | `trigger: glob` のときだけ使われる。CLI では効かなかったが、IDE やアプリのために残す。カンマ区切りの1つの文字列で、相対パスには `**/` を前に付ける（ `apps/web/**` は `**/apps/web/**` ） |

**`paths` 付きのルールも `trigger: glob` にしない。** Antigravity の CLI（ agy 1.6.1 ）は、合うファイルを読んでも `glob` のルールを本文にも一覧にも出しませんでした（ `**/` の有無に関わらず。2026-12-21 に確かめた）。`model_decision` のルールは、パスと説明の一覧に必ず並び、関係するときに開かれます。リポジトリのルールの `description` には、どのファイルを扱うときのルールかを書きます。

`paths` の無い（いつも読む）ルールは置き場で `trigger` を分けます。

| 置き場 | `trigger` | 理由 |
| --- | --- | --- |
| リポジトリ | `always_on` | 本数が少なく、Antigravity の予算に収まる |
| グローバル | `model_decision` と、1行目の見出しと同じ文の `description` | 全部を `always_on` にすると予算を超え、大きいファイルから順に全文の代わりにパスだけが渡される |

Antigravity では常に効くルールとグローバルのルールが合わせて20,000トークンまでです（ [Antigravity の Rules](https://antigravity.google/docs/rules.md) ）。グローバルのルール48本を `always_on` で渡したところ、18本だけが全文で入り、14KB の `~/.gemini/GEMINI.md`（ `AGENTS.md` ）までパスだけに落とされました。`model_decision` にすると `AGENTS.md` は全文に戻り、ルールは「パスと説明」の一覧として並んで、関係するときに開かれます（2026-12-21 に agy 1.6.1 で確かめた）。

`description` と見出しが食い違うと、一覧から開くルールを選び違えます。dotfiles の `pre-commit` が `trigger` の無いルールと、`description` が見出しと違うルールを止めます。

## 指示・ルール・スキル以外の設定は、Claude Code の設定から生成する

MCP・サブエージェント・権限の禁止・フック・プラグインは、ツールごとに書式が違うのでリンクでは渡せません。Claude Code の設定を正本にし、dotfiles の `scripts/sync_agent_configs.py` が Codex と Antigravity の設定を生成します。編集するのは Claude Code 側だけです。生成先を手で直しても、次に生成したときに上書きされます。

| 正本（Claude Code） | Codex | Antigravity |
| --- | --- | --- |
| `~/.claude.json` の `mcpServers` | `~/.codex/config.toml` の目印付きの区画 | `~/.gemini/config/mcp_config.json` |
| `~/.claude/agents/*.md` | `~/.codex/agents/<名前>.toml` | `~/.gemini/config/agents/<名前>.md` |
| `settings.json` の `permissions.deny`（ `Bash(...)` だけ） | `~/.codex/rules/claude-code.rules` | `~/.gemini/antigravity-cli/settings.json` の `permissions.deny` |
| `settings.json` の `permissions.allow`（ `Bash(...)` と MCP の道具） | `~/.codex/rules/claude-code.rules`（ `Bash(...)` だけ） | `~/.gemini/antigravity-cli/settings.json` の `permissions.allow` |
| `settings.json` の `permissions.defaultMode`（ `auto` ） | `~/.codex/config.toml` の先頭の `approvals_reviewer = "auto_review"` | `~/.gemini/antigravity-cli/settings.json` の `agentMode: "auto"`（サンドボックスが無い環境では既定のモードで動く） |
| スクリプトの `HOOKS` に挙げたフック | `~/.codex/hooks.json` | `~/.gemini/config/hooks.json` の `claude-code` |
| 有効なプラグインのうち、スキルか MCP を持つもの | `codex plugin add` | `agy plugin import` |

生成は、dotfiles のコミット・マージ・チェックアウトのあと（ `link_agent_assets.sh` から）と、Claude Code のセッション開始時（ `hooks/sync-other-agents.sh` ）に走ります。MCP の追加（ `claude mcp add` ）は dotfiles を通らないので、後者で拾います。中身が変わったファイルだけを更新し、生成先にもともとある設定（ほかのツールが入れた MCP・フック・プラグイン）は残します。

**フックは本体を1本だけ書き、`hooks/cross-agent-adapter.py` を挟んで渡す。** Codex の入出力は Claude Code とほぼ同じで、Antigravity は形が違います（ `toolCall.args.CommandLine`・`{"decision": "deny"}` ）。変換スクリプトが、各ツールの入出力を Claude Code の形へ読み替えます。渡すのは、Claude Code の会話記録や専用の道具（ `AskUserQuestion` など）に頼らないフックだけです。

フックが確認を求める（ `permissionDecision: "ask"` ）と、Antigravity では確認の画面が出ます。Codex のフックは確認に対応していないので、止めて（ `deny` ）、ユーザーに確かめてから実行するよう理由として伝えます。そのため Codex では、`guard-pr-operations.sh` が確認を求める操作（PR の ready 化など）は、承諾しても通りません。人が自分で実行します。

生成スクリプトは、mise のシムではない `/usr/bin/python3` で呼びます。Go がまだ入っていない環境（新しいマシン・復元の検証）では、mise のシムの `python3` を呼ぶと、mise が設定にある `go:` のツールの準備で `go` のシムを呼び続け、プロセスの上限に達するためです。

| 渡さないもの | 理由 |
| --- | --- |
| MCP の環境変数とヘッダーの値 | 秘匿値を写さない。Codex には変数名の参照（ `env_vars` ）で渡し、Antigravity には環境変数を持つサーバーを生成しない |
| MCP の許可のうち、道具の名前の途中に `*` があるもの（ `get_*` ） | Antigravity は道具の名前そのものか、サーバー全体しか書けない。Codex の規則はコマンドだけ |
| Claude Code 専用のプラグイン（LSP・画面の表示・Codex を呼ぶ橋渡し） | ほかのツールで動かない。スキルも MCP も持たないものは自動で外れ、両方を持つものはスクリプトの `PLUGIN_EXCLUDE` で外す |
| 秘匿値を伏せるフック（Codex だけ） | Codex は出力の書き換えにまだ対応していない。Antigravity でも、失敗したコマンドのエラー欄（ `error` ）は書き換えられないので伏せられない |

Codex は、手で入れたフックを `/hooks` で信頼するまで動かしません。フックを足したら、Codex で一度 `/hooks` を開いて信頼します。

## ほかのエージェントが読まないもの

| 仕組み | Claude Code | Codex | Antigravity | 差の埋め方 |
| --- | --- | --- | --- | --- |
| `.claude/rules/` | 読む | 読まない。Markdown のルールのフォルダを読む仕組みが無い | 読まない。`.agents/rules/` と `~/.gemini/config/rules/` なら読む | Antigravity にはリンクを張る。Codex には `AGENTS.md` に「ルールを開いて従う」と書く |
| `paths` での読み込み | 効く | 効かない | 効かない。CLI では `trigger: glob` も効かなかった | Antigravity には `model_decision` と、対象のファイルを書いた `description` で一覧に出す（上記「ルールのフロントマター」） |
| `.claude/skills/` | 読む | 読まない | 読まない | `.agents/skills/` にリンクを張る |
| `@path` での読み込み | 効く | 記載が無い | `@[名前](パス)` の形なら効く。ワークスペースの外は読まない | `@` に「読んでから従う」の文を添える |

Claude Code が `AGENTS.md` を読むのは v2.1.277 からです。`cc-plugin-agents-md@builtin` という名前は v2.1.285 からで、それより前は `agents-md@builtin` でした。この設定は `~/.claude/settings.json` で効き、プロジェクトの `settings.json` では無視されます（ [Claude Code の memory](https://code.claude.com/docs/en/memory#choose-which-instruction-files-load) ）。

**Codex の「Rules」は同じ名前の別の機能です。** `~/.codex/rules/` と `<repo>/.codex/rules/` に置く Starlark の `.rules` ファイルで、Codex がサンドボックスの外で実行してよいコマンドを決めます。振る舞いの規約を書く場所ではないので、Markdown のルールやそのリンクを `.codex/rules/` に置かない。

**ルールはリンクを張らず、読みに行かせる。** Codex は Markdown のルールのフォルダを読む仕組みを持たないので、`.agents/rules/` にリンクを張っても何も読まれません。`AGENTS.md` に「作業に関わるルールを開いて従う」と書き、Codex に自分で開かせます。

Markdown のルールを Codex でも `paths` 付きで読めるようにする要望（openai/codex#34002）と、ツールをまたぐ置き場として `.agents/rules/` を標準にする提案（agentsmd/agents.md#179）は出ています。どちらかが取り込まれて Codex がルールを読むようになったら、そのときにリンクを張る。

## 書き方は、どのエージェントが読んでも通じる形にする

**書き方はエージェントに依らない形を基本にする。** 「〜のときは〜する」のように、振る舞いと判断の基準を書きます。特定のツールの操作の手順に寄せると、そのツールが無いエージェントには読めません。

**ただし Claude Code での効き目を落とさない。** 実体は Claude Code が基準です。`@` をやめて普通のパスにすると、Claude Code は中身を読み込まなくなります。`AskUserQuestion` のようなツール名も、Claude Code では呼び出しの手掛かりになるので残す。

**`@` のパスは、`@` を書いたファイルの位置から書く。** Claude Code はルールや本体の中の `@` を、そのファイルがある位置から解決します。`.claude/rules/` 直下のルールからリポジトリ直下の `docs/` を指すなら `@../../docs/...` です。`@docs/...` と書くと `.claude/rules/docs/...` を指し、エラーも出ずに空振りします。読み込まれたかは文面では分からないので、指す先のファイルにほかに無い語を置き、`claude -p` にその語をコンテキストから答えさせて確かめる。

**通じないところは1か所の対応表で補う。** Claude Code にしか無い名前（ツール・`/名前` のスキル呼び出し・サブエージェント・フック）は、`AGENTS.md` の「Claude Code 以外のエージェントへ」の節に、意味と「無いときの代わり」を並べます。ルールやスキルに1本ずつ説明を足すと、同じ説明が散って片方だけ古くなります。新しい名前を使い始めたら、その対応表に1行足す。

## ルールやスキルを足したら、リンクが張られたかを見る

リポジトリではフォルダ単位のリンクなので、足すだけで渡ります。グローバルでは dotfiles にコミットしたときに git のフックが張ります。コミットする前に別のエージェントで使いたいときは、`scripts/link_agent_assets.sh` を手で流します。

消したときも同じで、先の消えたリンクはスクリプトが外します。実体の無いリンクを残すと、Codex と Antigravity が読めないルールやスキルを一覧に出します。

## 禁止する挙動

- 指示・ルール・スキルの写しを、エージェントごとに置くこと。片方だけ直されて食い違う
- 読まないエージェント向けにリンクを張ること。Codex の `.agents/rules/` は張っても読まれない
- リポジトリの `.agents/rules`・`.agents/skills` に、ファイルごとのリンクを張ること。フォルダ単位のリンク1本で足り、足すたびに張る手間と張り忘れが無くなる
- グローバルのルールを `always_on` にすること。予算を超えて `AGENTS.md` までパスだけに落とされる
- `.agents/rules/` に渡すルールに `trigger` を書かないこと、`globs` の相対パスに `**/` を付けないこと。どちらもエラーにならず、ルールが効かないだけになる
- Antigravity のワークフロー（ `.agents/workflows/`・`~/.gemini/config/global_workflows/` ）を作ること。非推奨で、手順はスキルに書く
- `.agents/` のリンクの側を編集すること。実体を直す
- `CLAUDE.md` を置くこと。リンクでも置かない。指示は `AGENTS.md` だけに書く
- ほかのエージェントに合わせて、`@` での読み込みをやめること。Claude Code が読み込まなくなる
- `@` のパスを、書いたファイルの位置ではなくリポジトリ直下を起点に書くこと。書いたファイルの位置から解決されるので、空振りする
- Claude Code にしか無い名前を使い始めて、`AGENTS.md` の対応表に足さないこと。ほかのエージェントは意味を取れない
- Markdown のルールやそのリンクを `.codex/rules/` に置くこと。そこはコマンドの実行の可否を決める `.rules` ファイルの置き場

## なぜ

- 同じ規約を複数のエージェントで使うなら、実体は1つでないと必ず食い違う
- Claude Code は `AGENTS.md` を読める。`CLAUDE.md` を残すと、どちらが指示の置き場かを読み手が毎回確かめることになる
- Claude Code を基準にしているので、実体は Claude Code の読む場所に置く。ほかのエージェントは、読む仕組みがある種類はリンクを辿り、無い種類は指示で開く
- Claude Code と Codex は読み込む場所と仕組みが違う。差を書いておかないと、片方でだけ効かない規約が増える

## 例外

- 特定のエージェントにしか意味の無い設定（ `settings.json`・`config.toml` ）は、それぞれの場所に置く

## 関連

- `rule_conventions.md` （ルールとスキルの置き分け）: ルールかスキルかの判定はあちら。本ルールは、決めた実体をほかのエージェントへどう渡すかを扱う
- `no_internal_names_in_public_assets.md` （公開側に社内固有名を書かない）: `home/` に置くリンクと実体も公開される。リンクは相対パスで張り、ユーザー名の入った絶対パスを書かない
