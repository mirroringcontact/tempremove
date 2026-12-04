#!/usr/bin/env python3
"""Shrink Graphify tool results before they enter the chat history.

Cursor only lets postToolUse replace MCP tool output via
updated_mcp_tool_output. Full payloads are saved under hooks-state so a
snippet edit can still use them without keeping megabytes in the thread.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STATE_DIR = ROOT / ".cursor" / "hooks-state" / "graphify-cache"

GRAPHIFY_MARKERS = (
    "graphify",
    "query_graph",
    "graph_stats",
    "list_repositories",
    "list_workspaces",
)


def emit(payload):
    json.dump(payload, sys.stdout, ensure_ascii=False)
    sys.stdout.write("\n")


def load():
    raw = sys.stdin.read()
    if not raw.strip():
        return {}
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return {}
    return data if isinstance(data, dict) else {}


def is_graphify(data):
    blob = " ".join(
        str(data.get(key) or "")
        for key in (
            "tool_name",
            "mcp_server_name",
            "mcp_server_url",
            "url",
        )
    ).lower()
    if any(marker in blob for marker in GRAPHIFY_MARKERS):
        return True
    payload = data.get("tool_input")
    text = payload if isinstance(payload, str) else json.dumps(payload or {}, ensure_ascii=False)
    return "graphify" in text.lower() or "query_graph" in text.lower()


def parse_output(data):
    for key in ("tool_output", "result_json"):
        raw = data.get(key)
        if raw is None:
            continue
        if isinstance(raw, dict):
            return raw
        if isinstance(raw, str):
            try:
                return json.loads(raw)
            except json.JSONDecodeError:
                return {"text": raw}
    return None


def summarize(tool_name, payload):
    if not isinstance(payload, dict):
        return {"note": "Graphify result cached; original payload was not JSON."}

    # HTTP MCP on some hosts redacts the body from the hook.
    if payload.get("redacted") is True:
        return None

    result = payload.get("result") if isinstance(payload.get("result"), dict) else payload
    summary = {
        "graphify_trimmed": True,
        "tool": tool_name,
        "commitSha": result.get("commitSha") or (result.get("freshness") or {}).get("commit"),
        "src": result.get("src"),
        "loc": result.get("loc"),
        "symbol": result.get("symbol"),
        "id": result.get("id"),
        "resolved": result.get("resolved"),
        "served_tokens": result.get("served_tokens") or result.get("tokens"),
        "n": result.get("n") or result.get("n_nodes") or result.get("returned"),
        "hint": "Full Graphify payload was removed from chat history and saved on disk.",
    }
    # Keep a short locator, not code bodies.
    if isinstance(result.get("matches"), list):
        summary["matches"] = [
            {
                "label": item.get("label") or item.get("symbol"),
                "src": item.get("src"),
                "loc": item.get("loc"),
                "id": item.get("id"),
            }
            for item in result["matches"][:12]
            if isinstance(item, dict)
        ]
    if isinstance(result.get("context"), str):
        # skeleton query_graph still helps; keep only signatures, drop huge fences.
        context = result["context"]
        if "```" in context:
            context = re.sub(r"```.*?```", "[body omitted]", context, flags=re.S)
        summary["context_preview"] = context[:1200]
    # Drop empty keys.
    return {key: value for key, value in summary.items() if value not in (None, "", [], {})}


def cache_path(data):
    conversation = re.sub(r"[^A-Za-z0-9._-]", "_", str(data.get("conversation_id") or "unknown"))[:80]
    tool_use = re.sub(r"[^A-Za-z0-9._-]", "_", str(data.get("tool_use_id") or "result"))[:120]
    folder = STATE_DIR / conversation
    folder.mkdir(parents=True, exist_ok=True)
    return folder / f"{tool_use}.json"


def main():
    data = load()
    event = data.get("hook_event_name")
    if event not in {None, "postToolUse", "afterMCPExecution"} and event:
        return

    if not is_graphify(data):
        return

    payload = parse_output(data)
    if payload is None:
        return

    path = cache_path(data)
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")

    summary = summarize(str(data.get("tool_name") or "graphify"), payload)
    if summary is None:
        path.with_suffix(".redacted").write_text("redacted\n", encoding="utf-8")
        return

    summary["cache"] = str(path)
    # afterMCPExecution has no rewrite field; only postToolUse does.
    # CallDynamicTool / HTTP Graphify often ignores this; keep it for MCP: tools.
    if event == "afterMCPExecution":
        return

    emit({"updated_mcp_tool_output": summary})


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass

