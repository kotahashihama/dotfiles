#!/usr/bin/env python3
"""Claude Code の設定を正本にして、Codex と Antigravity に同等の設定を生成する。

home/.claude/rules/agent_config.md の「指示・ルール・スキル以外の設定」の実行手段。
何度流しても同じ結果になり、中身が変わったファイルだけを書く。生成先にもともとある設定
（ほかのツールが入れた MCP・フックなど）は残し、このスクリプトが生成した部分だけを入れ替える。
どこかで失敗しても、警告を出して次の部分へ進み、終了コードは 0 にする（git のフックから呼ばれるため）。

| 正本（Claude Code） | Codex | Antigravity |
| --- | --- | --- |
| ~/.claude.json の mcpServers | ~/.codex/config.toml の生成用の区画 | ~/.gemini/config/mcp_config.json |
| ~/.claude/agents/*.md | ~/.codex/agents/<名前>.toml | ~/.gemini/config/agents/<名前>.md |
| settings.json の permissions.deny（ Bash(...) ） | ~/.codex/rules/claude-code.rules | ~/.gemini/antigravity-cli/settings.json の permissions.deny |
| settings.json の permissions.allow（ Bash(...) と MCP の道具） | ~/.codex/rules/claude-code.rules（ Bash だけ） | ~/.gemini/antigravity-cli/settings.json の permissions.allow |
| settings.json の permissions.defaultMode | ~/.codex/config.toml の先頭の approvals_reviewer | ~/.gemini/antigravity-cli/settings.json の agentMode |
| 下の HOOKS に挙げたフック | ~/.codex/hooks.json | ~/.gemini/config/hooks.json の "claude-code" |
| 有効なプラグインのうち、スキルか MCP を持つもの | codex plugin add（入っていないものだけ） | agy plugin import（入っていないか、バージョンが違うものだけ） |

MCP の環境変数は値を写さない。Codex には変数名の参照（ env_vars ）で渡し、Antigravity には
環境変数を持つサーバーを生成しない（変数名を参照する書き方を確かめていないため）。
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
CLAUDE = HOME / ".claude"
MARK = "claude-code から生成（ dotfiles の scripts/sync_agent_configs.py ）。編集は Claude Code 側の正本へ"
ADAPTER = "$HOME/.claude/hooks/cross-agent-adapter.py"

# ほかのツールへ渡すフック。Claude Code の会話記録や専用の道具（ AskUserQuestion など）に頼るものは入れない
# (Claude Code のイベント, スクリプト, 渡す先)
HOOKS = [
    ("PreToolUse", "block-known-footguns.sh", ("codex", "antigravity")),
    ("PreToolUse", "lint-github-body.sh", ("codex", "antigravity")),
    ("PreToolUse", "guard-pr-operations.sh", ("codex", "antigravity")),
    ("PreToolUse", "check-commit-message.sh", ("codex", "antigravity")),
    ("PreToolUse", "confirm-before-spending.sh", ("codex", "antigravity")),
    ("PostToolUse", "surface-swallowed-failures.sh", ("codex", "antigravity")),
    ("PostToolUse", "surface-deleted-comments.sh", ("codex", "antigravity")),
    ("PostToolUse", "remind-pr-description-after-push.sh", ("codex", "antigravity")),
    # Codex は出力の書き換えに対応していないので、秘匿値を伏せるフックは Antigravity にだけ渡す
    ("PostToolUse", "redact-secrets-in-output.py", ("antigravity",)),
    # Antigravity には UserPromptSubmit が無い
    ("UserPromptSubmit", "suggest-learn-rules.sh", ("codex",)),
]

# スキルか MCP を持っていても、Claude Code の仕組みに専用なので渡さないプラグイン
# （ codex は Claude Code から Codex を呼ぶ橋渡し、plan-progress は Claude Code の画面の進み具合の表示）
PLUGIN_EXCLUDE = {"codex@openai-codex", "plan-progress@zycck-mods"}

# Claude Code のサブエージェントの道具を、Antigravity の道具名へ
AGY_TOOLS = {"Read": ["read_file"], "Glob": ["read_file"], "Grep": ["read_file"], "Bash": ["run_command", "manage_task"],
             "Write": ["write_file"], "Edit": ["edit_file"], "MultiEdit": ["edit_file"], "WebSearch": ["search_web"], "WebFetch": ["search_web"]}

changed = []
warnings = []


def write(path: Path, text: str):
    """中身が変わったときだけ書く。リンクは辿って実体を書き換える"""
    path = Path(os.path.realpath(path))
    if path.exists() and path.read_text() == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    changed.append(str(path).replace(str(HOME), "~"))


def read_json(path: Path, default):
    try:
        t = path.read_text()
        return json.loads(t) if t.strip() else default
    except (FileNotFoundError, ValueError):
        return default


def section(fn):
    try:
        fn()
    except Exception as e:  # 1つの部分の失敗で、ほかの部分を止めない
        warnings.append(f"{fn.__name__}: {e}")


def toml_str(s: str) -> str:
    return json.dumps(s, ensure_ascii=False)  # TOML の基本文字列と同じ書き方になる


def frontmatter(md: str):
    m = re.match(r"^---\n(.*?)\n---\n(.*)$", md, re.S)
    if not m:
        return {}, md
    meta = {}
    for line in m.group(1).splitlines():
        if ":" in line and not line.startswith(" "):
            k, v = line.split(":", 1)
            meta[k.strip()] = v.strip()
    return meta, m.group(2).lstrip("\n")


# ---------------------------------------------------------------- MCP
def mcp_servers():
    return read_json(HOME / ".claude.json", {}).get("mcpServers", {})


def env_names(conf):
    env = conf.get("env") or {}
    return sorted(env.keys()) if isinstance(env, dict) else []


def codex_mcp():
    path = HOME / ".codex" / "config.toml"
    text = path.read_text() if path.exists() else ""
    begin, end = f"# >>> {MARK}\n", "# <<< claude-code から生成\n"
    outside = re.sub(re.escape(begin) + r".*?" + re.escape(end), "", text, flags=re.S)
    existing = set(re.findall(r"^\[mcp_servers\.([^.\]]+)\]", outside, re.M))
    blocks = []
    for name, conf in sorted(mcp_servers().items()):
        if name in existing:
            continue  # 手で書いた定義を優先する
        lines = [f"[mcp_servers.{name}]"]
        if conf.get("url"):
            lines.append(f"url = {toml_str(conf['url'])}")
            if conf.get("headers"):
                warnings.append(f"Codex の MCP {name}: headers は値を写さないので、手で bearer_token_env_var などを足す")
        else:
            lines.append(f"command = {toml_str(conf.get('command', ''))}")
            lines.append("args = [" + ", ".join(toml_str(a) for a in conf.get("args", [])) + "]")
        if env_names(conf):
            lines.append("env_vars = [" + ", ".join(toml_str(n) for n in env_names(conf)) + "]")
        blocks.append("\n".join(lines))
    body = begin + "\n\n".join(blocks) + ("\n" if blocks else "") + end
    new = outside.rstrip("\n") + "\n\n" + body
    write(path, new)


def codex_top():
    """TOML の一番上に置くキー（表の後ろに書くと、その表の中のキーになる）"""
    path = HOME / ".codex" / "config.toml"
    text = path.read_text() if path.exists() else ""
    begin, end = f"# >>> {MARK}（先頭）\n", "# <<< claude-code から生成（先頭）\n"
    outside = re.sub(re.escape(begin) + r".*?" + re.escape(end), "", text, flags=re.S)
    lines = []
    # Claude Code の auto（分類器が承認を判断する）に当たるのは、Codex の自動の審査
    reviewer = "auto_review" if permissions().get("defaultMode") == "auto" else "user"
    if not re.search(r"^approvals_reviewer\s*=", outside.split("\n[", 1)[0], re.M):
        lines.append(f"approvals_reviewer = {toml_str(reviewer)}")
    body = begin + "".join(l + "\n" for l in lines) + end
    write(path, body + outside.lstrip("\n"))


def agy_mcp():
    path = HOME / ".gemini" / "config" / "mcp_config.json"
    state_path = HOME / ".gemini" / "config" / ".claude-code-sync.json"
    state = read_json(state_path, {})
    conf = read_json(path, {})
    servers = conf.setdefault("mcpServers", {})
    for name in state.get("mcp", []):
        servers.pop(name, None)  # 前回生成したものを一度外す（正本から消えたものを残さない）
    made = []
    for name, c in sorted(mcp_servers().items()):
        if name in servers:
            continue  # 手で入れた定義を優先する
        if env_names(c) or c.get("headers"):
            warnings.append(f"Antigravity の MCP {name}: 環境変数かヘッダーを持つので生成しない（値を写さないため）")
            continue
        servers[name] = {"serverUrl": c["url"]} if c.get("url") else {"command": c.get("command", ""), "args": c.get("args", [])}
        made.append(name)
    write(path, json.dumps(conf, ensure_ascii=False, indent=2) + "\n")
    state["mcp"] = made
    write(state_path, json.dumps(state, ensure_ascii=False, indent=2) + "\n")


# ---------------------------------------------------------------- サブエージェント
def agents():
    out = {}
    for p in sorted((CLAUDE / "agents").glob("*.md")):
        meta, body = frontmatter(p.read_text())
        out[meta.get("name") or p.stem] = (meta, body)
    return out


def sync_dir(dir_: Path, suffix: str, files: dict):
    """生成したファイル（先頭近くに MARK がある）のうち、正本から消えたものを外す"""
    dir_.mkdir(parents=True, exist_ok=True)
    for p in dir_.glob(f"*{suffix}"):
        if p.stem not in files and MARK in p.read_text()[:400]:
            p.unlink()
            changed.append(f"削除 {str(p).replace(str(HOME), '~')}")
    for stem, text in files.items():
        write(dir_ / f"{stem}{suffix}", text)


def codex_agents():
    files = {}
    for name, (meta, body) in agents().items():
        cname = re.sub(r"[^a-z0-9_]", "_", name.lower())
        files[cname] = (f"# {MARK}: ~/.claude/agents/{name}.md\n"
                        f"name = {toml_str(cname)}\n"
                        f"description = {toml_str(meta.get('description', ''))}\n"
                        f"developer_instructions = {toml_str(body)}\n")
    sync_dir(HOME / ".codex" / "agents", ".toml", files)


def agy_agents():
    files = {}
    for name, (meta, body) in agents().items():
        tools = []
        for t in [x.strip() for x in meta.get("tools", "").split(",") if x.strip()] or list(AGY_TOOLS):
            for a in AGY_TOOLS.get(t, []):
                if a not in tools:
                    tools.append(a)
        files[name] = ("---\n"
                       f"# {MARK}: ~/.claude/agents/{name}.md\n"
                       f"name: {name}\n"
                       f"description: {json.dumps(meta.get('description', ''), ensure_ascii=False)}\n"
                       f"tools: [{', '.join(tools)}]\n"
                       "subagent: true\nmainAgent: false\n"
                       "---\n\n" + body)
    sync_dir(HOME / ".gemini" / "config" / "agents", ".md", files)


# ---------------------------------------------------------------- 権限（禁止だけ）
def permissions():
    return read_json(CLAUDE / "settings.json", {}).get("permissions", {})


def bash_prefixes(kind):
    """permissions.<kind> のうち Bash(...) のコマンドの部分。写した先ではどれも前方一致になる。

    許可は、前方一致の Bash(コマンド:*) だけを写す。完全一致の Bash(コマンド) を前方一致として写すと、
    後ろに何を付けても通る形に広がるので写さない。途中に * のあるものも同じ範囲にできないので写さない。
    禁止は、完全一致も前方一致として写す（広く止める側にずれるだけなので、閉じたまま）。
    """
    out = []
    for rule in permissions().get(kind, []):
        m = re.fullmatch(r"Bash\((.+?)(:\*)?\)", rule)
        if not m:
            continue
        cmd, wildcard = m.group(1).strip(), bool(m.group(2))
        if kind == "allow" and (not wildcard or "*" in cmd):
            warnings.append(f"権限の許可 {rule}: 前方一致の Bash(...:*) ではないので写さない（写した先で範囲が広がる）")
            continue
        out.append(cmd)
    return out


def deny_prefixes():
    for rule in permissions().get("deny", []):
        if not rule.startswith(("Bash(", "mcp__")):
            warnings.append(f"権限の禁止 {rule}: Bash のコマンドと MCP の道具以外は読み替えない")
    return bash_prefixes("deny")


def agy_mcp_servers():
    """Antigravity にある MCP のサーバー: {Claude Code の道具名の中のサーバーの部分（小文字）: Antigravity のサーバー名}

    Claude Code は mcp__<サーバー>__<道具> と mcp__plugin_<プラグイン>_<サーバー>__<道具>、Antigravity は
    設定のサーバー名と <プラグインのフォルダ名>_<サーバー> で呼ぶ。名前を推測すると別のサーバーを指しうるので、
    実在する名前から引く
    """
    out = {}
    for name in read_json(HOME / ".gemini" / "config" / "mcp_config.json", {}).get("mcpServers", {}):
        out[name.lower()] = name
    for d in (HOME / ".gemini" / "config" / "plugins").glob("*/"):
        conf = read_json(d / "mcp_config.json", {})
        for server in conf.get("mcpServers", conf):
            out[f"plugin_{d.name.lower()}_{server.lower()}"] = f"{d.name}_{server}"
    return out


def agy_mcp_rules(kind):
    """MCP の許可・禁止を Antigravity の mcp(サーバー/道具) へ。写せなかった禁止のサーバー（Claude Code 側の名前）も返す"""
    servers = agy_mcp_servers()
    out, unmapped = [], set()
    for rule in permissions().get(kind, []):
        if not rule.startswith("mcp__"):
            continue
        rest = rule[len("mcp__"):]
        hits = [k for k in servers if rest.lower().startswith(k + "__")]
        tool = rest[len(hits[0]) + 2:] if len(hits) == 1 else ""
        # Antigravity は道具の名前そのものか、サーバー全体（ * ）しか書けない
        if len(hits) != 1 or ("*" in tool and tool != "*"):
            warnings.append(f"権限の{'許可' if kind == 'allow' else '禁止'} {rule}: Antigravity で同じ範囲を書けないので写さない")
            if kind == "deny":
                unmapped.add(rest.split("__")[0].lower())
            continue
        out.append(f"mcp({servers[hits[0]]}/{tool})")
    return out, unmapped


def agy_mcp_allows():
    """許可は、写せなかった禁止と同じサーバーのものを外す（許可だけが残って、止めたいものが通るのを防ぐ）"""
    _, blocked = agy_mcp_rules("deny")
    servers = agy_mcp_servers()
    allows, _ = agy_mcp_rules("allow")
    # 比べるのは Claude Code 側の名前。写した先の名前（ Figma_figma ）は禁止の側に無い
    blocked_agy = {servers[b] for b in blocked if b in servers}
    return [a for a in allows if not any(a.startswith(f"mcp({b}/") for b in blocked_agy)
            and not any(a.lower().startswith(f"mcp({b}") for b in blocked)]


def codex_rules():
    lines = [f"# {MARK}: ~/.claude/settings.json の permissions.deny と allow", ""]
    for prefix in deny_prefixes():
        lines.append("prefix_rule(\n    pattern = [" + ", ".join(toml_str(t) for t in prefix.split()) + "],\n"
                     '    decision = "forbidden",\n'
                     f"    justification = {toml_str('Claude Code の設定で禁止しているコマンド: ' + prefix)},\n)")
    for prefix in bash_prefixes("allow"):
        lines.append("prefix_rule(\n    pattern = [" + ", ".join(toml_str(t) for t in prefix.split()) + "],\n"
                     '    decision = "allow",\n)')
    write(HOME / ".codex" / "rules" / "claude-code.rules", "\n".join(lines) + "\n")


def agy_permissions():
    path = HOME / ".gemini" / "antigravity-cli" / "settings.json"
    state_path = HOME / ".gemini" / "config" / ".claude-code-sync.json"
    state = read_json(state_path, {})
    conf = read_json(path, {})
    perms = conf.setdefault("permissions", {})
    for kind, made in (("deny", [f"command({p})" for p in deny_prefixes()] + agy_mcp_rules("deny")[0]),
                       ("allow", [f"command({p})" for p in bash_prefixes("allow")] + agy_mcp_allows())):
        lst = perms.setdefault(kind, [])
        lst[:] = [d for d in lst if d not in state.get(kind, [])]  # 前回生成した分を外してから入れ直す
        lst.extend(d for d in made if d not in lst)
        state[kind] = made
    # Claude Code の承認のモードに合わせる。auto はサンドボックスが無い環境では default で動く
    mode = {"auto": "auto", "acceptEdits": "accept-edits", "plan": "plan", "default": ""}.get(permissions().get("defaultMode", ""))
    if mode is not None:
        conf["agentMode"] = mode
    write(path, json.dumps(conf, ensure_ascii=False, indent=2) + "\n")
    write(state_path, json.dumps(state, ensure_ascii=False, indent=2) + "\n")


# ---------------------------------------------------------------- フック
def hook_command(target, script):
    return f'python3 "{ADAPTER}" {target} "$HOME/.claude/hooks/{script}"'


def codex_hooks():
    path = HOME / ".codex" / "hooks.json"
    conf = read_json(path, {})
    hooks = conf.setdefault("hooks", {})
    for ev in list(hooks):
        hooks[ev] = [g for g in hooks[ev] if not any("cross-agent-adapter.py" in h.get("command", "") for h in g.get("hooks", []))]
        if not hooks[ev]:
            del hooks[ev]
    for ev, script, targets in HOOKS:
        if "codex" not in targets:
            continue
        group = {"hooks": [{"type": "command", "command": hook_command("codex", script), "timeout": 30}]}
        if ev in ("PreToolUse", "PostToolUse"):
            group = {"matcher": "Bash", **group}
        hooks.setdefault(ev, []).append(group)
    write(path, json.dumps(conf, ensure_ascii=False, indent=2) + "\n")


def agy_hooks():
    path = HOME / ".gemini" / "config" / "hooks.json"
    conf = read_json(path, {})
    events = {}
    for ev, script, targets in HOOKS:
        if "antigravity" not in targets:
            continue
        events.setdefault(ev, []).append({"matcher": "run_command",
                                          "hooks": [{"type": "command", "command": hook_command("antigravity", script), "timeout": 30}]})
    conf["claude-code"] = events
    write(path, json.dumps(conf, ensure_ascii=False, indent=2) + "\n")


# ---------------------------------------------------------------- プラグイン
def portable_plugins():
    """Claude Code で有効なプラグインのうち、スキルか MCP を持つもの: {名前@マーケットプレイス: (場所, バージョン)}"""
    enabled = [k for k, v in read_json(CLAUDE / "settings.json", {}).get("enabledPlugins", {}).items() if v]
    installed = read_json(CLAUDE / "plugins" / "installed_plugins.json", {})
    installed = installed.get("plugins", installed)
    out = {}
    for key in enabled:
        ent = installed.get(key)
        ent = (ent[0] if isinstance(ent, list) and ent else ent) or {}
        path = Path(ent.get("installPath", "") or "/nonexistent")
        if key in PLUGIN_EXCLUDE or not path.is_dir():
            continue
        if (path / "skills").is_dir() or (path / ".mcp.json").exists():
            out[key] = (path, ent.get("version", ""))
    return out


def cli(args, timeout=120):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)


def agy_plugins():
    if not shutil_which("agy"):
        return
    state_path = HOME / ".gemini" / "config" / ".claude-code-sync.json"
    state = read_json(state_path, {})
    # 最後に取り込んだ（または取り込めなかった）Claude Code 側のバージョン。Antigravity の一覧は
    # 名前の大文字・小文字が変わり、コミット番号のバージョンを空にするので、比べる先にしない
    done = state.get("plugin_versions", {})
    have = {p["name"].lower() for p in json.loads(cli(["agy", "plugin", "list", "--json"]).stdout or "[]")}
    wanted = portable_plugins()
    for key, (path, version) in sorted(wanted.items()):
        name = key.split("@")[0]
        if done.get(key) == version and (name.lower() in have or done.get(key + "#failed")):
            continue
        r = cli(["agy", "plugin", "import", str(path)])
        done[key] = version
        if r.returncode == 0:
            done.pop(key + "#failed", None)
            changed.append(f"Antigravity のプラグイン {name} {version}")
        else:
            done[key + "#failed"] = True
            warnings.append(f"Antigravity のプラグイン {name}: 取り込みに失敗（このバージョンでは試し直さない） {r.stderr.strip()[:120]}")
    # 前回取り込んだもののうち、正本で無効になったものを外す
    for key in [k for k in done if "#" not in k and k not in wanted]:
        name = key.split("@")[0]
        if name.lower() in have:
            cli(["agy", "plugin", "uninstall", name])
            changed.append(f"Antigravity のプラグイン {name} を外した")
        done.pop(key, None)
        done.pop(key + "#failed", None)
    state.pop("plugins", None)
    state["plugin_versions"] = done
    write(state_path, json.dumps(state, ensure_ascii=False, indent=2) + "\n")

def codex_plugins():
    if not shutil_which("codex"):
        return
    state_path = HOME / ".codex" / ".claude-code-sync.json"
    state = read_json(state_path, {})
    failed = state.get("failed", {})
    config = (HOME / ".codex" / "config.toml").read_text()
    for key, (_path, version) in sorted(portable_plugins().items()):
        if f'[plugins."{key}"]' in config or failed.get(key) == version:
            continue  # 入っている、またはこのバージョンでは入らないと分かっている
        r = cli(["codex", "plugin", "add", key])
        if r.returncode == 0 and "Error" not in r.stderr + r.stdout:
            changed.append(f"Codex のプラグイン {key}")
            failed.pop(key, None)
        else:
            failed[key] = version
            warnings.append(f"Codex のプラグイン {key}: 追加に失敗（このバージョンでは試し直さない） {(r.stderr or r.stdout).strip().splitlines()[0][:120] if (r.stderr or r.stdout).strip() else ''}")
    state["failed"] = failed
    write(state_path, json.dumps(state, ensure_ascii=False, indent=2) + "\n")


def shutil_which(cmd):
    import shutil
    return shutil.which(cmd)


def main():
    for fn in (codex_top, codex_mcp, agy_mcp, codex_agents, agy_agents, codex_rules, agy_permissions, codex_hooks, agy_hooks, agy_plugins, codex_plugins):
        section(fn)
    print(f"Codex と Antigravity の設定の生成: 書き換えた {len(changed)} 件" + (f"（{', '.join(changed)}）" if changed else ""))
    for w in warnings:
        print(f"  ⚠️  {w}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
