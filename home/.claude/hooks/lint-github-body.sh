#!/bin/bash
#
# GitHub へ投稿する本文を、書式の規約に照らして弾く PreToolUse フック。
#
# 対象は取り消せない投稿だけ。PR 説明・コメント・レビュー・issue の本文が
# 外部へ出た後は、消しても通知と記録が残る。ルールは読み飛ばせるが、
# ここは必ず走る（/organize-rules の references/when-rules-fail.md の「6つ目。文章を直しても止まらないなら、フックへ寄せる」）。
#
# 判定できるのは本文の形だけ。中身が適切かは扱わない。
#
set -u

payload=$(cat)
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export HOOK_DIR
printf '%s' "$payload" | GH_LINT_MODE=check python3 -I -c '
import json, os, re, subprocess, sys

RAW = sys.stdin.read()
try:
    _p = json.loads(RAW)
    cmd = _p.get("tool_input", {}).get("command", "")
    CWD = _p.get("cwd") or os.getcwd()
except Exception:
    sys.exit(0)
if not cmd or not re.search(r"\bgh\s+(pr|issue|api)\b", cmd):
    sys.exit(0)

# --help を叩くだけのコマンドは投稿しない。フラグ名を grep するときに
# --body が文字列として現れ、本文の投稿と読み違える
#
# gh の手前は空白や | だけでなく $( や ` にもなる。単語でない文字を
# 広く許す（\w を挟むと mygh のような別コマンドには当たらない）
if re.search(r"(?:^|[^\w./-])gh\s[^|;&]*(?:--help\b|\s-h\b)", cmd):
    sys.exit(0)

# 本文を投稿しないサブコマンドは対象外
if re.search(r"\bgh\s+(pr|issue)\s+(list|view|checks|status|diff|ready|close|merge)\b", cmd) \
        and not re.search(r"--body|--comment\b", cmd):
    sys.exit(0)


def bodies(cmd):
    """コマンド文字列から、投稿される本文の候補を取り出す"""
    found = []
    # 1) ヒアドキュメント。本文と見なすのは、その手前に gh の本文フラグが
    #    あるときだけ。スクリプトのヒアドキュメントへ規約の文面として
    #    コマンドの書き方を書くと、全体を投稿本文と読み違える
    for m in re.finditer(r"<<-?[\x27\"]?([A-Za-z_][A-Za-z0-9_]*)[\x27\"]?\n(.*?)\n\s*\1\b",
                         cmd, re.S):
        head = cmd[:m.start()]
        if not re.search(r"\bgh\s+(pr|issue|api)\b", head):
            continue
        if not re.search(r"(--body\b|--body-file\b|--comment\b|\s-b\b|\s-F\b|body=)", head):
            continue
        found.append(m.group(2))
    # 2) --body / -b / -f body= に続く引用符つきの値。gh pr close・issue close の
    #    --comment も閉じるときのコメントとして投稿される。短い -c は bash -c と
    #    見分けられないので拾わない
    for m in re.finditer(r"(?:--body|--comment|-b|(?:-f|--field|--raw-field)\s+body)[= ]\s*"
                         r"([\x27\"])(.*?)\1", cmd, re.S):
        v = m.group(2)
        if "<<" not in v:
            found.append(v)
    # 3) --body-file のファイル実体
    for m in re.finditer(r"--body-file[= ]\s*([\x27\"]?)([^\s\x27\"]+)\1", cmd):
        try:
            found.append(open(m.group(2), encoding="utf-8").read())
        except OSError:
            pass
    return [f for f in found if f.strip()]


UNIT = (r"(?:万|億|千|百|つ|件|行|本|回|個|人|箇所|秒|分|時間|日|週|月|年|倍|割|"
        r"文字|字|語|種|通り|段|層|周|重|度|点|ファイル|ケース|パターン|コミット|"
        r"ページ|MB|GB|KB|TB|MiB|GiB|ms|%|vCPU|px)")
JA = r"[ぁ-んァ-ヶ一-龥々〜]"
YAKUMONO = r"[、。「」『』（）【】・？！]"

NOTE = "> このコメントは Claude Code を使って作成されています。"
NOTE_PR = "> この PR 説明は Claude Code を使って作成されています。"


def target_repo(cmd):
    """コマンドで指定した投稿先の owner/repo。指定が無ければ None

    gh の --repo と -R は同じ意味。-R は grep -R のように他のコマンドにもあるので、
    gh の呼び出しの中だけを見る
    """
    for seg in re.findall(r"\bgh\s[^;&|]*", cmd):
        m = re.search(r"(?:--repo[= ]|(?<!\S)-R[= ]?)\s*[\x27\"]?(?:https://github\.com/)?"
                      r"([\w.-]+/[\w.-]+)", seg)
        if m:
            return re.sub(r"\.git$", "", m.group(1))
    return None


def target_owner(cmd, cwd):
    """投稿先リポジトリの owner。決まらなければ None

    --repo / -R が最優先。無ければ作業ディレクトリの origin を見る。
    """
    repo = target_repo(cmd)
    if repo:
        return repo.split("/")[0]
    try:
        r = subprocess.run(["git", "-C", cwd, "remote", "get-url", "origin"],
                           capture_output=True, text=True, timeout=5)
    except Exception:
        return None
    if r.returncode != 0:
        return None
    m = re.search(r"github\.com[:/]([\w.-]+)/", r.stdout)
    return m.group(1) if m else None


def ours(owner):
    """その owner のリポジトリの運用をこちらが決めているか

    一覧は private 側（owner 名は社内の固有名を含むので公開側に置けない）。
    owner が決まらないときと一覧が無いときは「こちらのもの」に倒す。
    生成者表示は、要らないところに付けても消せるが、要るところで抜けると
    後から投稿を直すことになる（github_note_generated_by_claude.md）。
    """
    if not owner:
        return True
    # ~/.claude/hooks はリンクなので、実体へ直してから親を辿る
    d = os.path.realpath(os.environ.get("HOOK_DIR", ""))
    for _ in range(6):
        p = os.path.join(d, "private", ".claude", "our-github-owners.txt")
        if os.path.exists(p):
            try:
                names = [l.strip() for l in open(p, encoding="utf-8")
                         if l.strip() and not l.startswith("#")]
            except OSError:
                return True
            return owner.lower() in [n.lower() for n in names]
        nxt = os.path.dirname(d)
        if nxt == d:
            break
        d = nxt
    return True


def spacing(body):
    """日本語の表記。判定は check-japanese-spacing.py が持つ"""
    import importlib.util
    p = os.path.join(os.environ.get("HOOK_DIR", ""),
                     "check-japanese-spacing.py")
    if not os.path.exists(p):
        return []
    try:
        spec = importlib.util.spec_from_file_location("cjs", p)
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
        return m.check_text(body)
    except Exception:
        return []


# PR テンプレートが地の文として置く節。見出しから次の見出しまでを検査から外す。
# リポジトリ側が書いた文章なので、こちらの規約を当てても直す先が無い
# （github_writing.md の例外）。
TEMPLATE_SECTIONS = ("レビューのルール", "AI レビュー", "VRT (見た目の差分)")


def prose_lines(body):
    """自分が書いた地の文の行を (行番号, 生の行, コードを伏せた行) で返す

    除くのは、コードブロック・引用・HTML コメント・テンプレートの固定節。
    いずれも PR テンプレートの固定文で、リポジトリ側の文章なので逐語のまま残す
    （github_writing.md の例外）。
    """
    out, inblock, incomment, intemplate = [], False, False, False
    for n, line in enumerate(body.split("\n"), 1):
        if line.lstrip().startswith("```"):
            inblock = not inblock
            continue
        # 見出しに当たったらテンプレート節かどうかを判定し直す
        heading = re.match(r"^#{1,6}\s+(.+?)\s*$", line)
        if heading:
            intemplate = heading.group(1) in TEMPLATE_SECTIONS
        opened = "<!--" in line
        closed = "-->" in line
        skip = inblock or incomment or intemplate or opened or line.lstrip().startswith(">")
        if opened and not closed:
            incomment = True
        if closed:
            incomment = False
        if skip:
            continue
        out.append((n, line, re.sub(r"`[^`]*`", " ", line)))
    return out


def check(body, note_required=True):
    """規約違反を (規約名, 説明, 該当行) の一覧で返す"""
    hits = []
    stripped = body.strip()

    # コマンドコメントは本文をコマンド1行に保つ（github_writing.md）
    if re.fullmatch(r"/[a-z][a-z0-9-]*", stripped):
        return []

    lines = prose_lines(body)

    if note_required and "Claude Code を使って作成" not in body:
        hits.append(("github_note_generated_by_claude.md",
                     "末尾に生成者表示の Note ブロックが無い。次を本文の末尾へ空行1行を挟んで置く\n"
                     "  > [!NOTE]\n"
                     "  " + NOTE + "\n"
                     "  （PR 説明なら「" + NOTE_PR.lstrip("> ") + "」）", []))

    bad = [n for n, _r, l in lines if re.search(r"。\s*$", l)]
    if bad:
        hits.append(("github_writing.md",
                     "行末に句点がある。1文で改行し、行末の 。 は落とす（？ と ！ は残す）",
                     bad))

    # 表記の判定は check-japanese-spacing.py に集約する。ここに書き写すと、
    # 識別子の除外（ `#3145 の ` `d8d6db797 で ` ）のような後からの修正が
    # 片方にしか入らない。
    # ただし対象は地の文だけ。あちらは本文全体を見るので、行番号で絞る
    prose_numbers = {n for n, _raw, _l in lines}
    for n, name, _src in spacing(body):
        if n not in prose_numbers:
            continue
        hits.append(("references/japanese_notation.md",
                     "表記が規約に反している（%s）" % name, [n]))

    # 対になる記法。1文1行なので、行内で閉じていなければ壊れている。
    # 一括置換の直後にだけ出る形で、読んでも気づけない
    bad = []
    for n, raw, _l in lines:
        # コードスパンを先に落とす。`.claude/rules/**` のようなグロブを数えない
        rest = re.sub(r"`[^`]*`", " ", raw)
        if rest.count("**") % 2 or rest.count("~~") % 2 or rest.count("`") % 2:
            bad.append(n)
    if bad:
        hits.append(("github_writing.md",
                     "対になる記法が閉じていない（ `**` `~~` バッククォート）。"
                     "強調が行をまたいで効く。**読んでも気づけないので必ず数える**", bad))

    bad = [n for n, _r, l in lines if "——" in l]
    if bad:
        hits.append(("references/japanese_notation.md",
                     "ダッシュを使っている。句点で切って次の文にする", bad))

    bad = [n for n, _r, l in lines if re.search(r"\b(Closes|Fixes|Resolves)\s+#?\d", l, re.I)]
    if bad:
        hits.append(("skills/format-post/SKILL.md",
                     "自動クローズのキーワードがある。マージした瞬間に対象が閉じる。"
                     "参照だけなら #123 と書く", bad))

    bad = [n for n, _r, l in lines
           if re.search(r"自分の言葉で|自分の判断で|AI が書|Claude が判断", l)]
    if bad:
        hits.append(("github_writing.md",
                     "書き手の帰属を匂わせる表現がある。変更そのものを主語にする", bad))

    bad = [n for n, _r, l in lines
           if re.search(r"(FE|BE|フロント|バック|別リポ|担当|先方)\s*(と|の)?\s*連携|合意済み|エージェント\s*(間|と)|担当セッション|別セッション|(マージ順|リリース)\s*(の)?\s*調整", l)]
    if bad:
        hits.append(("no_agent_coordination_in_pr.md",
                     "エージェント間の調整に触れている。成果物には状態だけを書く", bad))

    # 課題キーのリンクと、URL の直後の約物。会話にだけ掛かっていた
    # 検査を投稿にも掛ける。判定はそれぞれのモジュールに1か所で持たせる
    import importlib.util

    def load(mod_name, file_name):
        spec = importlib.util.spec_from_file_location(mod_name, os.path.expanduser("~/.claude/hooks/" + file_name))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    try:
        links = load("links", "check-reference-links.py")
        bad = [n for n, raw, _l in lines
               if any(cat == "リンクにしていない課題キー" for cat, _k in links.check_links(raw))]
        if bad:
            hits.append(("report_formatting.md",
                         "課題キーがリンクになっていない。[PROJ-123](課題の URL) の形にする", bad))
    except Exception:
        pass
    try:
        report = load("report", "check-report-format.py")
        for n, raw, _l in lines:
            for cat, _t in report.check_report(raw):
                hits.append(("report_formatting.md",
                             cat, [n]))
    except Exception:
        pass

    return hits


def orphan_refs(body, repo=None):
    """owner を省略した #123 のうち、同一リポジトリに存在しないものを返す

    見るのは地の文だけ。テンプレートの固定節が参照する番号は、リポジトリ側
    の文章なので直せない
    """
    prose = "\n".join(raw for _n, raw, _l in prose_lines(body))
    nums = {m.group(1) for m in re.finditer(r"(?<![\w/])#(\d+)", prose)}
    if not nums:
        return []
    missing = []
    for n in sorted(nums, key=int):
        try:
            r = subprocess.run(["gh", "api", "repos/%s/issues/" % (repo or "{owner}/{repo}") + n,
                                "--jq", ".number"],
                               capture_output=True, timeout=4, cwd=CWD, text=True)
        except Exception:
            return []                    # 引けないなら黙って通す
        if r.returncode == 0:
            continue
        # 404だけが「存在しない」。リポジトリを解決できない等は通す
        if "HTTP 404" not in (r.stderr or ""):
            return []
        missing.append(n)
    return missing


ATTACH = re.compile(
    r"!\[[^\]]*\]\([^)]+\)"                      # 画像の記法
    r"|https://github\.com/user-attachments/\S+"   # 貼り付けた画像と動画
    r"|https://github\.com/[\w.-]+/[\w.-]+/assets/\S+"
    r"|<video\b[^>]*>", re.I)


def lost_attachments(cmd, body):
    """全文置換で消える添付を返す

    本文の書き直しは行が減るのが普通なので、行の差分では誤検知になる。
    添付だけは意図して消すことがほぼ無いので、そこに絞って見る。
    実際にユーザーが貼った動画2件を全文置換で消した事故がある。

    自分で貼った添付を補足コメントへ移すときのように、意図して消す場面がある。
    本文には誰が貼ったかが残らないので、消してよいものはコマンドの側で
    名指しする（ ALLOW_DROP_ATTACHMENTS=\x27<URL> <URL>\x27 gh pr edit ... ）。
    名指ししていない添付は今までどおり止める。URL は丸ごと書く（完全一致で比べる）。
    """
    if not re.search(r"\bgh\s+pr\s+edit\b", cmd):
        return []
    m = re.search(r"\bgh\s+pr\s+edit\s+(\d+)", cmd)
    # --repo を渡さないと、手元のリポジトリの同じ番号の PR と比べてしまう
    repo = target_repo(cmd)
    args = (["gh", "pr", "view"] + ([m.group(1)] if m else []) + (["--repo", repo] if repo else [])
            + ["--json", "body", "-q", ".body"])
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=15, cwd=CWD)
    except Exception:
        return []
    if r.returncode != 0:
        return []                      # PR を引けないときは通す
    now = set(ATTACH.findall(r.stdout))
    m = re.search(r"\bALLOW_DROP_ATTACHMENTS=([\x27\"])(.*?)\1", cmd, re.S) \
        or re.search(r"\bALLOW_DROP_ATTACHMENTS=(\S*)()", cmd)
    allowed = set((m.group(2) or m.group(1)).split()) if m else set()
    # URL の一部だけを書くと全部が通ってしまうので、添付の URL と完全一致で比べる
    def url_of(a):
        u = re.search(r"https://[^\s)\x27\"<>]+", a)
        return u.group(0) if u else a
    return sorted(a for a in now if a not in body and url_of(a) not in allowed)


def screen_files_without_images(cmd, cwd, bodies_list):
    """画面の部品を変えた PR を、画像を貼らずに作ろうとしていれば、その部品を返す

    /create-pr の手順4は、画面が変わる PR なら撮って貼ることを求める。
    スキルを通さずに gh pr create を打つと、この手順ごと抜ける。
    画面の確認が要らない PR（型の付け替えだけなど）は、NO_SCREENSHOT=<理由> を付けて名指しする。
    """
    if not re.search(r"\bgh\s+pr\s+create\b", cmd):
        return []
    if re.search(r"\bNO_SCREENSHOT=\S", cmd):
        return []
    if re.search(r"--attach\b", cmd):
        return []
    if any(re.search(r"!\[|<img\b|<video\b|user-attachments", b) for b in bodies_list):
        return []
    base = re.search(r"--base[= ]\s*([^\s\x27\"]+)", cmd)
    base = base.group(1) if base else "main"
    try:
        out = subprocess.run(
            ["git", "-C", cwd, "diff", "--name-only", "origin/%s...HEAD" % base],
            capture_output=True, text=True, timeout=20,
        )
    except Exception:
        return []                      # 差分を取れないときは通す
    if out.returncode != 0:
        return []
    return [
        f for f in out.stdout.split("\n")
        if f.endswith(".tsx") and not re.search(r"\.(test|spec|stories)\.tsx$", f)
    ]


problems = []
screens = screen_files_without_images(cmd, CWD, bodies(cmd))
if screens:
    problems.append("- 画面の部品を変えた PR に、画像も動画も貼られていない（%s ほか %d 件）\n"
                    "  → /verify-on-local で撮り、本文に ![alt](./x.webp) を書いて --attach で貼る\n"
                    "  → 画面の確認が要らない PR なら、コマンドの頭に NO_SCREENSHOT=\x27<理由>\x27 を付ける"
                    % (screens[0], len(screens) - 1))
note_required = ours(target_owner(cmd, CWD))
for body in bodies(cmd):
    for rule, msg, lines in check(body, note_required):
        where = ("（%s行目）" % "・".join(map(str, lines[:6]))) if lines else ""
        problems.append("- %s%s\n  → %s" % (msg, where, rule))
    for a in lost_attachments(cmd, body):
        problems.append("- 現在の本文にある添付が、新しい本文に入っていない\n"
                        "  %s\n"
                        "  → 全文置換で消える。ユーザーが後から貼ったものかもしれない\n"
                        "  → 自分で貼ったものを意図して消すなら、コマンドの頭に "
                        "ALLOW_DROP_ATTACHMENTS=\x27<URL>\x27 を付けて名指しする"
                        % a[:100])
    for n in orphan_refs(body, target_repo(cmd)):
        problems.append("- #%s が同一リポジトリに見つからない。他リポジトリなら "
                        "owner/repo#%s と書く\n  → github_writing.md"
                        % (n, n))

if not problems:
    sys.exit(0)

reason = ("GitHub へ投稿する本文が書式の規約に反しています。"
          "投稿は取り消せないので、直してから出してください。\n\n"
          + "\n".join(problems))
print(json.dumps({"hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": reason,
}}, ensure_ascii=False))
'
exit 0
