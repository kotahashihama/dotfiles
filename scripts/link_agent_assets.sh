#!/bin/bash
#
# エージェントの資産（ルール・スキル）を、各エージェントが読む場所へリンクで渡す。
#
# 実体は dotfiles の home/ と private/ の .claude/ に置き、Claude Code・Codex・Antigravity には
# リンクで同じものを渡す（home/.claude/rules/agent_config.md）。何度流しても同じ結果になる。
# dotfiles のコミット・マージ・チェックアウトのあとに git のフック（scripts/git-hooks/）が流す。
#
# 1. ~/.claude/rules・~/.claude/skills: home/ と private/ の各ルール・各スキルへ、絶対パスでリンクを張る
#    （足したのに張られていないものを張る。dotfiles を指していて先が消えたものは外す）
# 2. ~/.agents/skills: ~/.claude/skills/ の各スキルへ相対パスでリンクを張る（Codex と Antigravity の CLI・アプリが読む）
# 3. ~/.gemini/config/rules: ~/.claude/rules へのリンク1本にする（Antigravity がグローバルのルールとして読む）
# 4. MCP・サブエージェント・権限の禁止・フックを、scripts/sync_agent_configs.py で生成する
#
# リンクの置き場に実体（ほかのツールが入れたもの）があれば触らない。
#
set -u

home=${HOME:?}
# dotfiles の本体の場所は git から引く。worktree の中のスクリプトから流しても、本体を指すリンクを張るため
common=$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
if [ -n "$common" ]; then
  dotfiles=$(dirname "$common")
else
  dotfiles=$(cd "$(dirname "$0")/.." && pwd)
fi

linked=0 kept=0 removed=0

# 1. ~/.claude/rules・~/.claude/skills
for kind in rules skills; do
  dst="$home/.claude/$kind"
  mkdir -p "$dst"
  for layer in home private; do
    for src in "$dotfiles/$layer/.claude/$kind"/*; do
      [ -e "$src" ] || continue
      link="$dst/$(basename "$src")"
      if [ -L "$link" ]; then
        [ "$(readlink "$link")" = "$src" ] && continue
        rm -f "$link"
      elif [ -e "$link" ]; then
        kept=$((kept + 1))
        continue
      fi
      ln -s "$src" "$link"
      linked=$((linked + 1))
    done
  done
  for link in "$dst"/*; do
    [ -L "$link" ] || continue
    case "$(readlink "$link")" in
      "$dotfiles"/*) [ -e "$link" ] || { rm -f "$link"; removed=$((removed + 1)); } ;;
    esac
  done
done

# 2. ~/.agents/skills
src="$home/.claude/skills"
dst="$home/.agents/skills"
mkdir -p "$dst"
for entry in "$src"/*; do
  [ -e "$entry" ] || continue
  name=$(basename "$entry")
  target="../../.claude/skills/$name"
  link="$dst/$name"
  if [ -L "$link" ]; then
    [ "$(readlink "$link")" = "$target" ] && continue
    rm -f "$link"
  elif [ -e "$link" ]; then
    kept=$((kept + 1))
    continue
  fi
  ln -s "$target" "$link"
  linked=$((linked + 1))
done
for link in "$dst"/*; do
  [ -L "$link" ] || continue
  case "$(readlink "$link")" in
    ../../.claude/skills/*) [ -e "$link" ] || { rm -f "$link"; removed=$((removed + 1)); } ;;
  esac
done

# 3. ~/.gemini/config/rules
link="$home/.gemini/config/rules"
target="../../.claude/rules"
if [ -d "$home/.gemini" ]; then
  mkdir -p "$home/.gemini/config"
  if [ -L "$link" ]; then
    [ "$(readlink "$link")" = "$target" ] || { rm -f "$link"; ln -s "$target" "$link"; linked=$((linked + 1)); }
  elif [ -e "$link" ]; then
    kept=$((kept + 1))
  else
    ln -s "$target" "$link"
    linked=$((linked + 1))
  fi
fi

echo "エージェントの資産のリンク: 新しく張った ${linked} 本・実体があるので残した ${kept} 本・外した ${removed} 本"

# 4. リンクで渡せない設定（ MCP・サブエージェント・権限の禁止・フック）は、Claude Code の設定から生成する
# mise のシムの python3 は使わない。Go がまだ入っていない環境（新しいマシン・偽のホームでの検証）では、
# mise が設定の go: のツールの準備で go のシム（＝mise）を呼び続け、プロセスの上限まで増える
py=/usr/bin/python3
[ -x "$py" ] || py=python3
"$py" "$dotfiles/scripts/sync_agent_configs.py" || echo "⚠️  Codex と Antigravity の設定の生成に失敗しました。scripts/sync_agent_configs.py を手で流してください" >&2
