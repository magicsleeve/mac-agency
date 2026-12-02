"""알림 문구를 만드는 도우미. 훅 변환기가 쓴다."""

import json
from pathlib import Path
from typing import Any, Tuple

from macagency.i18n import t

BODY_LIMIT = 200
DETAIL_LIMIT = 20000  # 메뉴 카드를 펼쳤을 때 보여 줄 전체 내용 (알림에는 쓰지 않는다)


def clip(value: Any, limit: int = BODY_LIMIT) -> str:
    text = " ".join(str(value).split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def home_relative(path: Any) -> str:
    return str(path).replace(str(Path.home()), "~")


def title(agent_label: str, cwd: str, fallback: str) -> str:
    return "%s · %s" % (agent_label, Path(cwd).name if cwd else fallback)


def _plain(line: str) -> str:
    """마크다운 줄 머리(#, -, *, >, 1.)와 강조 기호를 걷어낸다."""
    line = line.strip()
    while line[:1] in ("#", ">", "-", "*", "+") and line[:2] not in ("**",):
        line = line[1:].strip()
    head, _, rest = line.partition(". ")
    if head.isdigit():
        line = rest
    return line.replace("**", "").replace("`", "").strip()


def _first_line(message: Any):
    """(줄 번호, 정리한 첫 줄). 코드 블록·표는 건너뛴다. 없으면 (-1, "")."""
    in_code = False
    for index, raw in enumerate(str(message).splitlines()):
        if raw.strip().startswith("```"):
            in_code = not in_code
            continue
        if in_code or raw.strip().startswith("|"):
            continue
        line = _plain(raw)
        if line:
            return index, line
    return -1, ""


def headline(message: Any, limit: int = 120) -> str:
    """메시지의 첫 줄. 길면 첫 문장까지, 그래도 길면 자른다."""
    _, line = _first_line(message)
    if len(line) > limit:
        for end in (". ", "다. ", "요. ", "。", "! ", "? "):
            cut = line.find(end)
            if 0 < cut < limit:
                return line[: cut + len(end)].strip()
    return clip(line, limit)


def summarize_message(message: Any, limit: int = BODY_LIMIT) -> str:
    """완료 알림 본문: 첫 줄(요약)을 앞에 두고, 남는 자리에 그 뒤 내용을 이어 붙인다."""
    index, _ = _first_line(message)
    if index < 0:
        return clip(message, limit)
    first = headline(message)
    remainder = clip("\n".join(str(message).splitlines()[index + 1:]), limit)
    room = limit - len(first) - 1
    return first + ("\n" + clip(remainder, room) if remainder and room > 20 else "")


def full_text(value: Any, limit: int = DETAIL_LIMIT) -> str:
    """줄바꿈을 살린 전체 내용 (아주 길면 자른다)."""
    text = str(value or "").strip()
    return text if len(text) <= limit else text[: limit - 1] + "…"


def tool_detail(tool: str, tool_input: Any) -> str:
    """승인 요청의 전체 내용: 명령은 그대로, 나머지 도구는 입력 전체(JSON)."""
    inp = tool_input if isinstance(tool_input, dict) else {}
    if tool.lower() in ("bash", "shell", "run_command", "exec_command"):
        command = inp.get("command") or inp.get("CommandLine") or inp.get("cmd") or tool_input
        if isinstance(command, list):
            command = " ".join(map(str, command))
        return full_text("$ " + str(command))
    return full_text(json.dumps(tool_input, ensure_ascii=False, indent=2))


def summarize_tool(tool: str, tool_input: Any) -> Tuple[str, str]:
    """(부제목, 본문). Claude Code·Codex 계열 도구 이름 기준."""
    inp = tool_input if isinstance(tool_input, dict) else {}
    lowered = tool.lower()
    if lowered in ("bash", "shell", "run_command", "exec_command"):
        command = inp.get("command") or inp.get("CommandLine") or inp.get("cmd") or tool_input
        if isinstance(command, list):
            command = " ".join(map(str, command))
        # Claude·Copilot은 description, Codex는 권한 상승 이유(justification)를 함께 보낸다
        summary = inp.get("description") or inp.get("justification")
        return clip(summary, 100) if summary else t("run_command"), "$ " + clip(command)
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
