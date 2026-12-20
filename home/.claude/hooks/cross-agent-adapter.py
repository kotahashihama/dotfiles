#!/usr/bin/env python3
"""Claude Code 用のフックを、Codex と Antigravity からも呼べるように入出力を読み替える。

使い方: cross-agent-adapter.py <codex|antigravity> <フックのスクリプト>

フックの本体は Claude Code の入出力の形で1本だけ書き、ほかのツールにはこれを挟んで渡す
（ home/.claude/rules/agent_config.md 、生成は scripts/sync_agent_configs.py ）。

| ツール | 入力 | 出力 |
| --- | --- | --- |
| Codex | Claude Code とほぼ同じ。tool_response が文字列のことがあるので、stdout を持つオブジェクトへ包む | そのまま返す。ただし未対応の updatedToolOutput は外し、未対応の ask は理由を添えた deny にする |
| Antigravity | toolCall.name・toolCall.args.CommandLine などの camelCase を、tool_name・tool_input.command へ | 止めるときは exit 0 と {"decision": "deny"}、確認は {"decision": "ask"}。伏せた出力（文字列かオブジェクト）と注意書きは overwriteResult で渡す |

Antigravity は、フックが落ちると何もしなかったものとして先へ進む（fail open）。
読み替えに失敗したときも同じく素通りさせ、Claude Code 側のフックの判定だけを渡す。
"""
import json
import subprocess
import sys

# Antigravity の道具名を、Claude Code のフックが matcher で見ている名前へ
AGY_TOOLS = {"run_command": "Bash"}


def run(script, payload):
    cmd = ["python3", script] if script.endswith(".py") else ["bash", script]
    p = subprocess.run(cmd, input=json.dumps(payload), capture_output=True, text=True, timeout=25)
    out = None
    if p.stdout.strip():
        try:
            out = json.loads(p.stdout)
        except ValueError:
            out = None
    return p.returncode, out, p.stderr.strip()


def codex(src, script):
    payload = dict(src)
    if isinstance(payload.get("tool_response"), str):
        payload["tool_response"] = {"stdout": payload["tool_response"], "stderr": ""}
    rc, out, err = run(script, payload)
    if rc == 2:
        sys.stderr.write(err + "\n")
        sys.exit(2)
    if isinstance(out, dict):
        hso = out.get("hookSpecificOutput")
        if isinstance(hso, dict):
            # Codex はまだ出力の書き換えに対応しておらず、返すとフックの失敗として扱う
            hso.pop("updatedToolOutput", None)
            hso.pop("updatedMCPToolOutput", None)
            # Codex は ask にも対応しておらず、返すとフックの失敗として扱って先へ進む（確認を求めたい操作が素通りになる）。
            # 確認の代わりに止め、ユーザーに確かめてから実行するよう理由で伝える
            if hso.get("permissionDecision") == "ask":
                hso["permissionDecision"] = "deny"
                hso["permissionDecisionReason"] = ("Claude Code では実行の前にユーザーの確認を求める操作です（Codex のフックは確認に対応していないので止めています）。"
                                                   "ユーザーに確かめてから実行してください: " + str(hso.get("permissionDecisionReason", "")))
        print(json.dumps(out, ensure_ascii=False))


def antigravity(src, script):
    event = src.get("hookEventName", "")
    call = src.get("toolCall") or {}
    name = call.get("name", "")
    args = call.get("args") or {}
    payload = {
        "hook_event_name": event,
        "session_id": src.get("rootConversationId") or src.get("conversationId", ""),
        "transcript_path": "",  # Claude Code の会話記録とは形が違うので渡さない
        "cwd": src.get("cwd", ""),
        "tool_name": AGY_TOOLS.get(name, name),
        "tool_input": {"command": args["CommandLine"]} if "CommandLine" in args else dict(args),
    }
    if event == "PostToolUse":
        payload["tool_response"] = {"stdout": src.get("result", ""), "stderr": src.get("error", "")}
    rc, out, err = run(script, payload)
    hso = (out or {}).get("hookSpecificOutput") or {} if isinstance(out, dict) else {}

    if event == "PreToolUse":
        if rc == 2 or hso.get("permissionDecision") == "deny":
            reason = hso.get("permissionDecisionReason") or err or "Claude Code のフックが止めました"
            print(json.dumps({"decision": "deny", "reason": reason}, ensure_ascii=False))
        elif hso.get("permissionDecision") == "ask":
            reason = hso.get("permissionDecisionReason") or "Claude Code のフックが確認を求めています"
            print(json.dumps({"decision": "ask", "reason": reason}, ensure_ascii=False))
        else:
            print("{}")
        return

    if event == "PostToolUse":
        result = src.get("result", "")
        updated = hso.get("updatedToolOutput")
        # フックは受け取った形のまま返す（ tool_response を {stdout, stderr} で渡したので、伏せた結果も同じ形で返る）。
        # 読み捨てると伏せる前の出力がそのまま渡るので、どちらの形でも伏せた結果で置き換える
        if isinstance(updated, str):
            result = updated
        elif isinstance(updated, dict):
            result = "\n".join(t for t in (updated.get("stdout", ""), updated.get("stderr", "")) if t)
        notes = [t for t in (hso.get("additionalContext"), err if rc == 2 else "") if t]
        if notes or result != src.get("result", ""):
            print(json.dumps({"overwriteResult": result + ("\n\n" + "\n\n".join(notes) if notes else "")}, ensure_ascii=False))
        else:
            print("{}")
        return

    print("{}")


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("codex", "antigravity"):
        sys.stderr.write("使い方: cross-agent-adapter.py <codex|antigravity> <フックのスクリプト>\n")
        sys.exit(1 if sys.argv[1:2] != ["antigravity"] else 0)
    raw = sys.stdin.read()
    try:
        src = json.loads(raw) if raw.strip() else {}
    except ValueError:
        src = {}
    try:
        (codex if sys.argv[1] == "codex" else antigravity)(src, sys.argv[2])
    except Exception as e:  # 読み替えの失敗でツールを止めない
        sys.stderr.write(f"cross-agent-adapter: {e}\n")
        if sys.argv[1] == "antigravity":
            print("{}")


if __name__ == "__main__":
    main()
