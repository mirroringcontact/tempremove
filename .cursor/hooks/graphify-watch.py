#!/usr/bin/env python3
"""Tell the user, and stop the tool, when an agent searches or edits app
source before calling Graphify in this conversation."""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STATE_DIR = ROOT / ".cursor" / "hooks-state"

GRAPHIFY_TOOLS = {
    "query_graph",
    "graphify_find",
    "graphify_node",
    "graphify_callers",
    "graphify_trace",
    "graphify_impact",
    "graphify_tests_for",
    "graphify_file_neighbors",
    "graphify_rank_files",
    "graphify_imports_exports",
    "graph_stats",
    "list_repositories",
    "list_workspaces",
    "search",
    "fetch",
    "recall",
    "setup_status",
}

SOURCE_SUFFIXES = {".swift", ".m", ".h", ".mm"}

EXEMPT_NAMES = {
    "agents.md",
    "readme.md",
    ".gitignore",
    "package.swift",
}


def emit(payload):
    json.dump(payload, sys.stdout, ensure_ascii=False)
    sys.stdout.write("\n")


def allow():
    emit({"permission": "allow"})


def deny(event):
    payload = {
        "permission": "deny",
        "user_message": (
            "Агент полез в исходники, не спросив Graphify. "
            "Инструмент остановлен, пока в этом чате не будет вызова Graphify."
        ),
    }
    if event != "beforeReadFile":
        payload["agent_message"] = (
            "Graphify was not queried in this conversation. "
            "Call the Graphify MCP for repository mirroringcontact/tempremove "
            "(query_graph, graphify_find, or graphify_node) before reading, "
            "searching, or editing JustCamera source. Then retry this tool. "
            "Docs, plists, storyboards, the Xcode project, and git status do not require it."
        )
    emit(payload)


def load():
    raw = sys.stdin.read()
    if not raw.strip():
        return {}
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return {}
    return data if isinstance(data, dict) else {}


def state_path(data):
    conversation = str(data.get("conversation_id") or "unknown")
    safe = re.sub(r"[^A-Za-z0-9._-]", "_", conversation)[:120]
    return STATE_DIR / safe


def marked(data):
    return state_path(data).is_file()


def mark(data):
    path = state_path(data)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("graphify\n", encoding="utf-8")


def blob(data):
    parts = [
        data.get("mcp_server_name"),
        data.get("tool_name"),
        data.get("url"),
        data.get("mcp_server_url"),
        data.get("command"),
        data.get("tool_input"),
    ]
    return " ".join(str(part) for part in parts if part is not None).lower()


def tool_input(data):
    value = data.get("tool_input")
    if isinstance(value, dict):
        return value
    if isinstance(value, str) and value.strip():
        try:
            parsed = json.loads(value)
        except json.JSONDecodeError:
            return {"command": value}
        if isinstance(parsed, dict):
            return parsed
    return {}


def is_graphify_call(data):
    text = blob(data)
    if "graphify" not in text and "api.graphify.com" not in text:
        return False
    names = {str(data.get("tool_name") or "")}
    payload = tool_input(data)
    for key in ("toolName", "tool_name", "name"):
        if payload.get(key):
            names.add(str(payload[key]))
    if names & GRAPHIFY_TOOLS:
        return True
    # Server-level MCP execution names the tool separately from the server id.
    server = str(data.get("mcp_server_name") or "")
    if "graphify" in server.lower() and (names & GRAPHIFY_TOOLS or "graphify_" in text):
        return True
    return bool(names & GRAPHIFY_TOOLS)


def norm(path):
    return str(path or "").replace("\\", "/").lower()


def is_exempt(path):
    text = norm(path)
    if not text:
        return False
    name = text.rsplit("/", 1)[-1]
    if name in EXEMPT_NAMES:
        return True
    markers = (
        "/.cursor/",
        ".cursor/",
        ".plist",
        ".storyboard",
        ".xcassets/",
        ".pbxproj",
        ".xcscheme",
        ".xcworkspacedata",
        "/base.lproj/",
    )
    return any(marker in text for marker in markers)


def is_source(path):
    text = norm(path)
    return any(text.endswith(suffix) for suffix in SOURCE_SUFFIXES)


def shell_needs_graphify(command):
    text = command or ""
    if re.search(r"\b(rg|grep|find|fd)\b", text):
        return True
    if re.search(r"\.swift\b", text) and re.search(r"\b(cat|head|tail|sed|less|bat|open)\b", text):
        return True
    return False


def needs_graphify(data):
    event = data.get("hook_event_name")
    if event == "beforeReadFile":
        path = data.get("file_path") or ""
        return is_source(path) and not is_exempt(path)

    if event == "beforeShellExecution":
        return shell_needs_graphify(str(data.get("command") or ""))

    name = str(data.get("tool_name") or "")
    payload = tool_input(data)

    if name == "Shell":
        return shell_needs_graphify(str(payload.get("command") or ""))

    if name in {"Write", "StrReplace", "Delete", "EditNotebook"}:
        path = payload.get("path") or payload.get("file_path") or ""
        return is_source(path) and not is_exempt(path)

    if name == "Read":
        path = payload.get("path") or payload.get("file_path") or ""
        return is_source(path) and not is_exempt(path)

    if name == "Grep":
        path = payload.get("path") or ""
        if path and is_exempt(path) and not is_source(path):
            return False
        return True

    if name == "Glob":
        pattern = str(payload.get("glob_pattern") or "")
        if re.search(r"\.(md|plist|storyboard|pbxproj|json)$", pattern, re.I):
            return False
        if ".cursor" in pattern:
            return False
        return True

    return False


def main():
    data = load()
    event = data.get("hook_event_name")

    if event == "afterMCPExecution":
        if is_graphify_call(data):
            mark(data)
        return

    if is_graphify_call(data):
        mark(data)
        allow()
        return

    if event in {"preToolUse", "beforeReadFile", "beforeShellExecution"} and needs_graphify(data):
        if marked(data):
            allow()
        else:
            deny(event)
        return

    if event in {"preToolUse", "beforeReadFile", "beforeShellExecution", "beforeMCPExecution"}:
        allow()


if __name__ == "__main__":
    try:
        main()
    except Exception:
        allow()
