#!/bin/bash
#
# お金がかかる操作（ドメインの購入・予約枠の購入など）を、ユーザーの確認の画面で
# 止める PreToolUse フック（decide_or_ask.md の「お金がかかる操作は」）。
#
# 「ドメインの取得を頼む」を購入の許可と読み、金額を伝えずに登録した。頼んだ時点では、
# ユーザーは金額を知らない。
#
# 1. 金額の書かれていないコマンドは deny で返し、コマンドの頭に
#    SPEND='<対象・金額・返金できるか・続けてかかるか>' を付けさせる
# 2. 書いてあれば ask で返す。auto モードでも分類器には任されず、SPEND の中身を添えた
#    確認の画面がユーザーに出る
#
# MCP のツールには SPEND を付ける場所が無いので、名前で見分けて ask だけを返す。
#
# 見られるのは、コマンドとツールの名前の形まで。スクリプトの中から呼ぶ購入・ブラウザの
# 画面で押す購入・使った分だけ後から請求される設定は見えないので、ルールが受け持つ。
# わざと隠した書き方までは追わない。普段の書き方の購入を拾うためのもの。
#
set -u

payload=$(cat)

# Bash は呼び出しが多いので、買う動作の語を含まないものは Python を起動せずに通す
printf '%s' "$payload" | grep -qiE 'buy|purchase|registrar|domain|addons|commitment|savings|upgrade|subscription' || exit 0

python3 -I - "$payload" <<'PY'
import json, re, sys

try:
    d = json.loads(sys.argv[1])
except Exception:
    raise SystemExit(0)

name = str(d.get("tool_name", ""))
inp = d.get("tool_input") or {}


def answer(decision, reason):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": decision,
        "permissionDecisionReason": reason,
    }}, ensure_ascii=False))
    raise SystemExit(0)


if name.startswith("mcp__"):
    # buy_domain も buyDomain も、buy と domain に分ける
    words = set(re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", name.rsplit("__", 1)[-1]).lower().replace("-", "_").split("_"))
    deals = [
        ({"register", "renew", "transfer"}, {"domain", "domains"}),
        ({"create", "renew", "transfer", "restore"}, {"registrar"}),
        ({"upgrade"}, {"plan", "account", "subscription"}),
        ({"create"}, {"savings", "commitment"}),
    ]
    reads = words & {"get", "list", "check", "search", "describe", "status"}
    # webhook などの subscription は契約ではないので、ほかの語が付いていれば見ない
    if not reads and (words & {"buy", "purchase"} or words == {"create", "subscription"} or any(words & do and words & what for do, what in deals)):
        answer("ask", f"お金がかかる操作の見込みです（{name}）。対象・金額・返金できるか・続けてかかるかを聞いていなければ、断ってください")
    raise SystemExit(0)


def heredoc(m):
    """中身は別のプログラムに渡す文章なので見ない。シェルに渡すものだけは、コマンドとして残す"""
    before = re.split(r"[\n;&|(]", m.string[:m.start()])[-1]
    return m[3] + (f"\n{m[4]}\n" if re.match(r"\s*(?:\S*/)?(?:ba|z)?sh\b", before) else "")


def quoted(m):
    """引用符の中の文とコメントは、コマンドの単語ではない。空白の無いもの（URL など）は中身に戻し、
    二重引用符の中の $(…) とバッククォートは、値を受け取るために動くコマンドなので残す"""
    if m[0].startswith("#"):
        return ""
    if not re.search(r"\s", m[0]):
        return m[1] or m[2] or ""
    runs = re.findall(r"\$\((.*?)(?:\)|\Z)|(?<!\\)`(.*?)(?:(?<!\\)`|\Z)", m[2] or "", flags=re.S)
    return "_" + "".join(f"\n{a or b}\n" for a, b in runs)


cmd = str(inp.get("command", "")).replace("\\\n", " ")
spend = re.search(r"\bSPEND=(?:'([^']*)'|\"([^\"]*)\")", cmd)
spend = (spend[1] or spend[2] or "").strip() if spend else ""
cmd = re.sub(r"(?<!<)<<(?!<)-?\s*(['\"]?)(\w+)\1([^\n]*)\n(.*?)(?:\n\s*\2(?=\n|$)|\Z)", heredoc, cmd, flags=re.S)
# bash -c '…' と eval '…' の中身はコマンドなので、引用符を外して見る
cmd = re.sub(r"\b(?:(?:ba|z)?sh\s+-\w*c|eval)\s+(['\"])(.*?)\1", r"\n\2\n", cmd, flags=re.S)
cmd = re.sub(r"'([^']*)'|\"((?:\\.|[^\"\\])*)\"|(?:^|(?<=[\s;&|(]))#[^\n]*", quoted, cmd, flags=re.M)

# 実際に動くコマンドの前に付くものと、そのうち次の語を値に取るオプション
WRAPPERS = set("npx bunx pnpx sudo env time command nohup xargs with-secrets if elif while until then do else ! {".split())
WITH_VALUE = set("-I -n -P -L -u -g -p -C -F --filter --dir --cwd --prefix --package".split())
# 買う動作の語が、検索する語・ファイル名・テストの名前として出てくるもの
NOT_SHOPS = set("""
git gh bee grep rg egrep fgrep ugrep find fd ls cat bat less head tail sed awk cut tr sort uniq wc echo printf print
cd cp mv rm mkdir touch diff cmp jq yq man which type export test [ [[ for case open code
python python3 node deno go cargo make task docker kubectl terraform brew mise
vitest jest playwright pytest tsc eslint oxlint biome
""".split())
SPENDING = re.compile("|".join([
    r"\sbuy(?=[\s-])|\s\S+\s+purchase(?=[\s-])",  # vercel domains buy / aws ec2 purchase-reserved-instances-offering
    r"\sregistrar\s(?:.*\s)?(?:create|renew|transfer-in|restore)\s",  # cf registrar registrations create
    r"\sdomains?\s(?:.*\s)?(?:register|renew|transfer|transfer-in)\s",  # gcloud domains registrations register
    r"\s(?:register-domain|renew-domain|transfer-domain|enable-domain-auto-renew)\s",  # aws route53domains register-domain
    r"\s(?:accounts|zones)\s+subscriptions\s+(?:create|update|edit)\s",  # cf zones subscriptions create（有料プラン）
    r"\saddons:(?:create|upgrade)\s",  # heroku addons:create
    r"\scommitments\s+create\s|\screate-savings-plan\s",  # gcloud compute commitments create
]), re.I)
WEB = re.compile(r"://(?!localhost|127\.|\[::1\])\S*?/(?:registrar|buy|purchase)(?=[/?\s])", re.I)
WRITES = re.compile(r"(?:-X\s*|--request[ =]|\s)(?:POST|PUT|PATCH)\b|\s(?:-d|--data\S*|--json|-F|--form\S*)(?=\s|$)")


def spends(part):
    words, packages = part.split(), False
    while words:
        head = words[0]
        if re.match(r"\w+=", head) or head in WRAPPERS:
            words = words[1:]
        elif head.startswith("-"):
            words = words[2 if head in WITH_VALUE else 1:]
        elif head in {"pnpm", "npm", "yarn", "bun"}:
            words, packages = words[1:], True
        elif packages and head in {"exec", "dlx", "x"}:
            words = words[1:]
        elif packages and head in {"run", "add", "install", "i", "remove", "update", "create", "init"}:
            return False
        elif head == "mise" and words[1:2] in (["exec"], ["x"]):
            words = words[words.index("--") + 1:] if "--" in words else words[2:]
        else:
            break
    if not words:
        return False
    program, rest = words[0].rsplit("/", 1)[-1], words[1:]
    if program in NOT_SHOPS or {"--help", "-h"} & set(rest) or rest[:1] == ["help"]:
        return False
    # 対応していないコマンドは --dry-run を読み飛ばして本当に買うので、効くと分かっているものだけ通す
    if "--dry-run" in rest and (program == "cf" or rest[0] == "ec2"):
        return False
    if program in {"curl", "wget", "http", "https", "xh"}:
        return bool(WEB.search(part + " ") and WRITES.search(part))
    return bool(SPENDING.search(" " + " ".join(w for w in rest if not w.startswith("-")) + " "))


if not any(spends(p) for p in re.split(r"[;&|\n()`]+", cmd)):
    raise SystemExit(0)
if not re.search(r"\d", spend):
    answer("deny", "お金がかかるコマンドの見込みです。頼まれた作業でも、ユーザーが金額を知らないまま流しません。"
           "金額を調べてから、コマンドの頭に SPEND='<対象>・<金額（通貨つき）>・<返金できるか>・<続けてかかるか>' を付けてください。"
           "その中身を添えて、ユーザーに確認の画面が出ます（decide_or_ask.md）。お金がかからないと確かめたなら、SPEND='0円・<理由>' と書いてください")
answer("ask", f"お金がかかる操作です: {spend}")
PY
