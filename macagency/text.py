"""알림 문구를 만드는 도우미. 훅 변환기가 쓴다."""

import json
from pathlib import Path
from typing import Any, Tuple

from macagency.i18n import t

BODY_LIMIT = 200


def clip(value: Any, limit: int = BODY_LIMIT) -> str:
    text = " ".join(str(value).split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def home_relative(path: Any) -> str:
    return str(path).replace(str(Path.home()), "~")


def title(agent_label: str, cwd: str, fallback: str) -> str:
    return "%s · %s" % (agent_label, Path(cwd).name if cwd else fallback)


def summarize_tool(tool: str, tool_input: Any) -> Tuple[str, str]:
    """(부제목, 본문). Claude Code·Codex 계열 도구 이름 기준."""
    inp = tool_input if isinstance(tool_input, dict) else {}
    lowered = tool.lower()
    if lowered in ("bash", "shell", "run_command", "exec_command"):
        command = inp.get("command") or inp.get("CommandLine") or inp.get("cmd") or tool_input
        if isinstance(command, list):
            command = " ".join(map(str, command))
        return inp.get("description") or t("run_command"), "$ " + clip(command)
    if tool in ("Edit", "MultiEdit", "Write", "NotebookEdit", "Read", "apply_patch"):
        path = inp.get("file_path") or inp.get("notebook_path") or inp.get("path") or ""
        verb = t({"Read": "read_file", "Write": "write_file"}.get(tool, "edit_file"))
        return verb, clip(home_relative(path) if path else json.dumps(tool_input, ensure_ascii=False))
    if tool == "WebFetch":
        return t("web_fetch"), clip(inp.get("url", ""))
    if tool == "WebSearch":
        return t("web_search"), clip(inp.get("query", ""))
    if tool.startswith("mcp__"):
        _, server, name = (tool.split("__", 2) + ["", ""])[:3]
        return "MCP %s · %s" % (server, name), clip(json.dumps(tool_input, ensure_ascii=False))
    return tool, clip(json.dumps(tool_input, ensure_ascii=False))
