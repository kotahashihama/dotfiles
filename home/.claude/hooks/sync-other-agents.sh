#!/bin/bash
#
# SessionStart フック。Claude Code の設定を正本に、Codex と Antigravity の設定を追随させる。
#
# MCP の追加（ claude mcp add ）は dotfiles のコミットを通らないので、git のフックでは拾えない。
# セッションを始めるたびに scripts/link_agent_assets.sh（中で sync_agent_configs.py も呼ぶ）を裏で流す。
# 何度流しても同じ結果になる。起動を待たせないよう裏で流し、出力は捨てる。
#
self=$(readlink -f "$0" 2>/dev/null || echo "$0")
dotfiles=$(cd "$(dirname "$self")/../../.." 2>/dev/null && pwd)
script="$dotfiles/scripts/link_agent_assets.sh"
[ -f "$script" ] && (bash "$script" >/dev/null 2>&1 &)
exit 0
