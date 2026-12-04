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

# Full reads of these files are what blew the token bill. graphify_node
# returns one symbol; beforeReadFile would ship the whole file.
HEAVY_FILES = {
    "videolibrary.swift",
    "viewcontroller.swift",
    "videoeditor.swift",
}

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


def deny(event, heavy=False):
    if heavy:
        user_message = (
            "Чтение VideoLibrary.swift, ViewController.swift или VideoEditor.swift целиком остановлено. "
            "Это тысячи строк в контекст. Нужен graphify_node по одному символу."
        )
        agent_message = (
            "Do not read VideoLibrary.swift, ViewController.swift, or VideoEditor.swift. "
            "They are thousands of lines. Use graphify_find, then one graphify_node "
            "with limit 5 on the symbol you will edit. "
            "StrReplace of a known snippet is still allowed."
        )
    else:
        user_message = (
            "Агент полез в исходники, не спросив Graphify. "
            "Инструмент остановлен, пока в этом чате не будет вызова Graphify."
        )
        agent_message = (
            "Graphify was not queried in this conversation. "
            "Call Graphify for repository mirroringcontact/tempremove "
            "(graphify_find, graphify_rank_files, or one graphify_node with limit 5) "
            "before reading, searching, or editing JustCamera source. Then retry this tool. "
            "Do not call query_graph. "
            "Docs, plists, storyboards, the Xcode project, and git status do not require it."
        )
    payload = {"permission": "deny", "user_message": user_message}
    if event != "beforeReadFile":
        payload["agent_message"] = agent_message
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


def is_heavy(path):
    return norm(path).rsplit("/", 1)[-1] in HEAVY_FILES


def command_dumps_heavy(command):
    text = norm(command)
    return any(name in text for name in HEAVY_FILES)


def shell_needs_graphify(command):
    text = command or ""
    if re.search(r"\b(rg|grep|find|fd)\b", text):
        return True
    if re.search(r"\.swift\b", text) and re.search(r"\b(cat|head|tail|sed|less|bat|open)\b", text):
        return True
    return False


def blocks_heavy(data):
    """True when the tool would pull a whole large file into the transcript."""
    event = data.get("hook_event_name")
    if event == "beforeReadFile":
        if not is_heavy(data.get("file_path")):
            return False
        # An edit loads the file as a headless read so it can apply a snippet.
        # An agent Read carries the conversation model and would copy the file
        # into the chat.
        return str(data.get("model") or "") != "headless"
    if event == "beforeShellExecution":
        return command_dumps_heavy(data.get("command"))
    name = str(data.get("tool_name") or "")
    payload = tool_input(data)
    if name == "Shell":
        return command_dumps_heavy(payload.get("command"))
    # StrReplace is presented as a Read of the file it patches. beforeReadFile
    # is what keeps that file out of the chat.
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


def graphify_tool_name(data):
    payload = tool_input(data)
    for key in ("toolName", "tool_name", "name"):
        value = payload.get(key)
        if value:
            return str(value)
    name = str(data.get("tool_name") or "")
    if name.startswith("MCP:"):
        return name.split(":", 1)[1]
    return name


def graphify_args(data):
    payload = tool_input(data)
    args = payload.get("arguments")
    if isinstance(args, dict):
        return args
    return payload if isinstance(payload, dict) else {}


def fat_graphify_reason(data):
    """Why this Graphify call must not run. Its result would stay in history."""
    tool = graphify_tool_name(data)
    args = graphify_args(data)
    if tool == "query_graph":
        return (
            "query_graph pastes full function bodies into the chat, and Cursor keeps them on every later turn. "
            "Use graphify_find or graphify_rank_files. "
            "Read source with one graphify_node, limit 5, for the symbol you will edit."
        )
    if tool == "graphify_node":
        raw_limit = args.get("limit", 12)
        try:
            limit = int(raw_limit)
        except (TypeError, ValueError):
            limit = 12
        if limit > 5:
            return (
                "graphify_node limit must be 5 or less so neighbor lists stay small. "
                "Retry the same symbol with limit 5."
            )
    return None


def main():
    data = load()
    event = data.get("hook_event_name")

    if event == "afterMCPExecution":
        if is_graphify_call(data):
            mark(data)
        return

    if is_graphify_call(data):
        reason = fat_graphify_reason(data)
        if reason and event in {"preToolUse", "beforeMCPExecution"}:
            emit({
                "permission": "deny",
                "user_message": "Толстый запрос Graphify остановлен, чтобы он не осел в истории чата.",
                "agent_message": reason,
            })
            return
        mark(data)
        allow()
        return

    if event in {"preToolUse", "beforeReadFile", "beforeShellExecution"} and blocks_heavy(data):
        deny(event, heavy=True)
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
