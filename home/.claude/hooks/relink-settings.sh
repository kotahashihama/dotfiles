#!/bin/bash
#
# ~/.claude/settings.json がリンクでなくなっていたら、中身をリポジトリへ戻して
# 張り直す SessionStart フック。
#
# clauth はアカウントを切り替えるたびに settings.json を書き換える。プロファイルの
# env と model の設定を混ぜ込む仕様で、一時ファイルを rename するのでリンクが実体に
# 置き換わる。止める設定は無い。
#
# 放っておくと、リポジトリ側を編集しても効かない。動いているのは実ファイルのほうで、
# フックを足しても発火しない状態になる。
#
# 実ファイルの中身は、リポジトリの中身に重ねて戻す。clauth が書いた分（ env・model ）を
# 捨てないため。丸ごと写すと、実ファイルが {} のときにリポジトリの設定が全部消える
# （2026-12-21 04:01 に、Dayflow が起動した Claude Code でこのフックが走って起きた）。
# 差分が出れば report-dotfiles-state.sh が未コミットとして知らせる。
set -u

S="$HOME/.claude/settings.json"
[ -e "$S" ] || exit 0
[ -L "$S" ] && exit 0   # リンクのままなら何もしない

# 起点は AGENTS.md。settings.json を起点にすると、まさに壊れているときに引けない。
# clauth はこちらを触らない
link=$(readlink "$HOME/.claude/AGENTS.md" 2>/dev/null) || exit 0
[ -n "$link" ] || exit 0
repo=$(git -C "$(dirname "$link")" rev-parse --show-toplevel 2>/dev/null) || exit 0

T="$repo/home/.claude/settings.json"
[ -f "$T" ] || exit 0

# 重ね方: リポジトリの中身を土台に、実ファイルにある項目だけを上書きする。入れ子のオブジェクトは
# 項目ごとに重ね、項目を消すことはしない。JSON として読めなければ戻さない。
# mise のシムの python3 は使わない（ Go が入っていない環境で go のシムを呼び続けるため）。
# -I で、いまいるフォルダと PYTHON の環境変数を読み込みの対象から外す。このフックは開いたリポジトリの
# 中で走るので、そこに置かれた json.py などを読み込まないようにする
result=$(/usr/bin/python3 -I - "$S" "$T" <<'EOF'
import json, sys
src, dst = sys.argv[1], sys.argv[2]
try:
    real = json.load(open(src))
    repo = json.load(open(dst))
except ValueError:
    print("broken"); sys.exit(0)
if not isinstance(real, dict) or not isinstance(repo, dict):
    print("broken"); sys.exit(0)
def merge(base, over):
    out = dict(base)
    for k, v in over.items():
        out[k] = merge(out[k], v) if isinstance(v, dict) and isinstance(out.get(k), dict) else v
    return out
merged = merge(repo, real)
if merged == repo:
    print("same"); sys.exit(0)
# リポジトリと同じ整形（インデント2・末尾の改行）で書く
open(dst, "w").write(json.dumps(merged, ensure_ascii=False, indent=2) + "\n")
print("merged")
EOF
) || exit 0
case $result in
  merged) msg="実ファイルの項目をリポジトリへ重ねて戻し、張り直しました" ;;
  same) msg="張り直しました（リポジトリに無い項目は無かった）" ;;
  *) msg="張り直しました（実ファイルが JSON として読めなかったので、中身は戻していません）" ;;
esac

rm -f "$S" && ln -s "$T" "$S" || exit 0
printf '%s\n' "~/.claude/settings.json が実ファイルになっていたので、${msg}。clauth がアカウントを切り替えると起きます"
