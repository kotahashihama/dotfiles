#!/bin/bash
#
# このターンに書いた Markdown を、文章の点検に通したかを見る Stop フック。
#
# 後から読まれる文章は /japanese-tech-writing → /yomiyasu:yomiyasu に通す規約だが
# （no_ai_style_writing.md）、書き終えた区切りが来ない経路で抜けた。
# スクラッチパッドで書いて gh api でそのままコミットした規約文書が、
# 4本とも通さずに入っている。規約の文面を足しても同じ形で抜けるので、
# 形で止める。
#
# 通したかは、書いた後に /yomiyasu:yomiyasu を呼んだか、同梱の検査を走らせたかで見る。
# あわせて、書いた .md を agy-review（ agy-review-or-api.py か agy_review.py ）に渡したかも見る。agy の指摘を採ると
# 本文が変わるので、agy は書いた後かどうかを問わず、その会話の中で一度渡していれば通す。
# agy は長い文書で数分かかり、通したあとのターンで仕上げることが多いので、ターンでは区切らない。
# 文書の隣に agy の結果（ `<文書の名前>.agy.txt` ）があれば、それでも通したとみなす。
# 中身まで直したかは見ない（それは点検の側の仕事）。
#
set -u

payload=$(cat)

python3 -I - "$payload" <<'PY'
import io, json, os, re, sys, tempfile

try:
    d = json.loads(sys.argv[1])
except Exception:
    raise SystemExit(0)

pid = str(d.get("prompt_id", ""))
if not pid:
    raise SystemExit(0)

HOME = os.path.expanduser("~")
# auto memory は会話の記録で、読み物ではない
# メモリの実体はリンクの先（dotfiles の private/.claude-memory/）にあり、パスは解決した形で届く
SKIP_PREFIXES = tuple({os.path.join(HOME, ".claude", "projects") + os.sep,
                       os.path.realpath(os.path.join(HOME, ".claude", "projects")) + os.sep}
                      | {os.path.realpath(os.path.join(HOME, ".claude", "projects", d, "memory")) + os.sep
                         for d in (os.listdir(os.path.join(HOME, ".claude", "projects"))
                                   if os.path.isdir(os.path.join(HOME, ".claude", "projects")) else [])
                         if os.path.islink(os.path.join(HOME, ".claude", "projects", d, "memory"))})
# 一時ディレクトリは使い捨ての置き場で、後から読まれない
TEMP_PREFIXES = tuple(sorted({os.path.realpath(t) + os.sep for t in (tempfile.gettempdir(), "/tmp")}))

# Bash で .md を書く形。読むだけのコマンド（cat・grep）は拾わない
WRITE_IN_CMD = re.compile(
    r"""(?:>\|?|\btee(?:\s+-a)?)\s*['"]?([^\s'";|&<>]+\.md)\b"""
    r"""|\bsed\s+-i\s+(?:''\s+)?(?:-e\s+)?(?:'[^']*'|"[^"]*"|\S+)\s+(?:-e\s+\S+\s+)*([^\s'";|&<>]+\.md)\b""")
# .md を投稿する形。スクリプトの中で書いて投稿する経路を拾うためで、
# このターンで点検を通した後のファイルを投稿するのは数えない
POST_IN_CMD = re.compile(r"""(?:--body-file|-F\s+body=@)\s*['"]?([^\s'";|&<>]+\.md)\b""")
REVIEW_IN_CMD = re.compile(r"yomiyasu_(?:lint|diff|check)\.py")
# agy-review（Gemini に読ませる）のスクリプト
AGY_IN_CMD = re.compile(r"agy_review\.py|agy-review-or-api\.py")
MD_ARG = re.compile(r"""(?:^|[\s'"=])([^\s'";|&<>]+\.md)\b""")
# cd していれば、相対パスはそこから解決する。先頭に限らず、; や && の後ろの cd も拾う
CD_ANY = re.compile(r"""(?:^|[;&|\n])\s*cd\s+['"]?([^\s'";|&]+)['"]?""")


def is_review_skill(name):
    name = str(name or "")
    return name == "yomiyasu" or name.endswith(":yomiyasu")


def scan():
    """このターン（最後に人が入力してから）で、最後に点検を通した後に書いた .md と、agy に渡していない .md"""
    pending, reviewed = [], set()
    written, agy = [], set()
    try:
        f = io.open(str(d.get("transcript_path", "")), encoding="utf-8")
    except Exception:
        return pending, []
    with f:
        for line in f:
            if '"tool_use"' not in line and '"human"' not in line:
                continue
            try:
                e = json.loads(line)
            except Exception:
                continue
            if e.get("type") == "user" and (e.get("origin") or {}).get("kind") == "human":
                pending, reviewed = [], set()
                written = []   # agy は会話の中で一度通していればよいので、ここでは空にしない
                continue
            base = e.get("cwd") or d.get("cwd") or os.getcwd()
            for b in (e.get("message") or {}).get("content") or []:
                if not (isinstance(b, dict) and b.get("type") == "tool_use"):
                    continue
                name = b.get("name")
                inp = b.get("input") or {}
                if name == "Skill" and is_review_skill(inp.get("skill")):
                    reviewed.update(pending)
                    pending = []
                    continue
                if name in ("Write", "Edit", "MultiEdit"):
                    p = str(inp.get("file_path", ""))
                    if p.endswith(".md"):
                        pending.append(os.path.realpath(p))
                        written.append(os.path.realpath(p))
                elif name == "Bash":
                    cmd = str(inp.get("command", ""))
                    for cd in CD_ANY.finditer(cmd):
                        to = cd.group(1)
                        # 移動先が展開前の変数なら、どこへ移ったか分からない
                        base = None if (base is None or any(c in to for c in "$`")) \
                            else os.path.join(base, os.path.expanduser(to))

                    def resolve(p, base=base):
                        p = os.path.expanduser(p)
                        if not os.path.isabs(p) and base is None:
                            return None
                        return os.path.realpath(p if os.path.isabs(p) else os.path.join(base, p))
                    if AGY_IN_CMD.search(cmd):
                        agy.update(resolve(m.group(1)) for m in MD_ARG.finditer(cmd))
                        continue
                    if REVIEW_IN_CMD.search(cmd):
                        # 検査に渡した .md も点検済みにする。スクリプトの中で書いた
                        # ファイルは pending に入らないので、ここで覚えないと
                        # 点検した後の投稿を数えてしまう
                        reviewed.update(pending)
                        reviewed.update(resolve(m.group(1)) for m in MD_ARG.finditer(cmd))
                        pending = []
                        continue
                    for m in WRITE_IN_CMD.finditer(cmd):
                        pending.append(resolve(m.group(1) or m.group(2)))
                        written.append(resolve(m.group(1) or m.group(2)))
                    for m in POST_IN_CMD.finditer(cmd):
                        p = resolve(m.group(1))
                        if p not in reviewed:
                            pending.append(p)
                        written.append(p)
    return keep(pending), [p for p in keep(written) if p not in agy and not has_agy_record(p)]


def has_agy_record(p):
    """agy の結果を `--out <文書の名前>.agy.txt` で文書の隣に残していれば、通したとみなす。
    スクリプトの中から流した agy は、コマンドにファイルの名前が出ないので記録で見る"""
    return p.endswith('.md') and os.path.exists(p[:-3] + '.agy.txt')


def keep(paths):
    """使い捨ての置き場と、実在のパスでないものを外し、重複を除く"""
    seen, out = set(), []
    for p in paths:
        if p is None or p in seen or p.startswith(SKIP_PREFIXES) or p.startswith(TEMP_PREFIXES):
            continue
        # 展開されないまま残った変数や、引用の中の文字列は実在のパスではない
        if any(c in p for c in "$`\\\n"):
            continue
        # yomiyasu の点検が作業フォルダの直下に作る置き場。比べるための写しを置くので後から読まれない
        if os.sep + ".yomiyasu" + os.sep in p:
            continue
        seen.add(p)
        out.append(p)
    return out


files, no_agy = scan()
if not files and not no_agy:
    raise SystemExit(0)

# 止める回数は入口の stop-checks.sh が数える（Stop フック共通）

lines = []
for title, ps in (("**書いた Markdown を、文章の点検（ /yomiyasu:yomiyasu ）に通していません**", files),
                  ("**書いた Markdown を、agy-review に通していません**", no_agy)):
    if not ps:
        continue
    lines += [title, "", "```"]
    for p in ps[:6]:
        lines.append(p.replace(HOME, "~", 1))
    if len(ps) > 6:
        lines.append("ほか %d件" % (len(ps) - 6))
    lines += ["```", ""]
lines += ["/japanese-tech-writing を当て、agy-review（ with-secrets python3 ~/.claude/scripts/agy-review-or-api.py にファイルを渡す）で Gemini に読ませてから、",
          "/yomiyasu:yomiyasu を通し、直してから返してください。",
          "後から読まれる文章（README・docs/・ルール・スキル・PR 本文・コメント）は、短くても対象です。",
          "読まれない下書き（使い捨てのメモ・テスト用の入力）なら、その旨を1行書いて終えてください。",
          "  → no_ai_style_writing.md の「文章の点検を通す場面と順序」"]
sys.stderr.write("\n".join(lines))
raise SystemExit(2)
PY
