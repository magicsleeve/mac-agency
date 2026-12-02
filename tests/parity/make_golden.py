"""Swift 이전(core/)용 기대값을 Python 구현으로 만든다.

  /usr/bin/python3 tests/parity/make_golden.py

core/Tests/MacAgencyCoreTests/Golden/*.json을 다시 쓴다. Swift 테스트가 같은 입력으로 같은 결과를 내는지 비교한다.
Python 구현을 바꾸면 다시 돌린다. Swift로 다 옮기고 Python을 지울 때 이 파일도 지운다.
"""

import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
os.environ.update({"MACAGENCY_LANG": "ko", "MACAGENCY_FRONTMOST": "", "HOME": "/Users/tester",
                   "MACAGENCY_HOME": "/nonexistent/macagency", "COPILOT_HOME": "/nonexistent/copilot"})

from macagency import hooks, text  # noqa: E402

OUT = ROOT / "core/Tests/MacAgencyCoreTests/Golden"
FIXTURES = ROOT / "tests/fixtures"

RESULTS = [
    {"protocol": 1, "outcome": outcome, "text": reply, "source": "notification", "reason": ""}
    for outcome, reply in (("allow", ""), ("always", ""), ("deny", ""), ("reply", "  다음 지시\n둘째 줄 "), ("reply", "  "),
                           ("click", ""), ("dismissed", ""), ("timeout", ""), ("cancelled", ""))
]

# 픽스처 밖의 입력: 변환기 분기를 더 덮는다
EXTRA = {
    ("claude", "v2_1", "PermissionRequest"): [
        {"session_id": "s1", "cwd": "/w/proj", "tool_name": "AskUserQuestion",
         "tool_input": {"questions": [{"question": "어느 쪽으로 할까요?\n  A 또는 B"}]}},
        {"session_id": "s1", "cwd": "/w/proj", "tool_name": "ExitPlanMode", "tool_input": {"plan": "1. 고친다\n2. 테스트"}},
        {"session_id": "s1", "cwd": "/w/proj", "tool_name": "mcp__github__create_issue",
         "tool_input": {"title": "버그", "labels": ["a", "b"], "n": 1.5, "ok": True, "none": None}},
        {"session_id": "s1", "cwd": "/w/proj", "tool_name": "Edit", "permission_mode": "auto",
         "tool_input": {"file_path": "/Users/tester/w/a.py", "old_string": "x", "new_string": "y"},
         "permission_suggestions": [{"type": "addRules", "rules": [{"toolName": "Edit"}, {"toolName": "Bash", "ruleContent": "ls:*"}]}]},
        {"session_id": "s1", "cwd": "/w/proj", "tool_name": "Task", "tool_input": {"prompt": "조사"}},
        {"session_id": "s1", "tool_name": "Bash", "tool_input": {"command": "rm -rf build", "description": "빌드 폴더 지우기"}},
    ],
    ("claude", "v2_1", "Stop"): [
        {"session_id": "s2", "cwd": "/w/p", "last_assistant_message": "## 정리\n\n- **첫째**: 고쳤어요. 그리고 길게 이어지는 설명이 여기에 있어요.\n```\ncode\n```\n| a | b |\n끝."},
        {"session_id": "s2", "cwd": "/w/p", "stop_hook_active": True},
    ],
    ("codex", "v0_172", "PermissionRequest"): [
        {"session_id": "c1", "cwd": "/w/x", "tool_name": "apply_patch", "tool_input": {"path": "src/a.rs"}},
        {"session_id": "c1", "cwd": "/w/x", "tool_name": "Bash", "tool_input": {"command": ["git", "push"], "justification": "원격에 올리기"}},
        {"session_id": "c1", "cwd": "/w/x", "tool_name": "WebSearch", "tool_input": {"query": "swift testing"}},
    ],
    ("copilot", "v1_0", "permissionRequest"): [
        {"sessionId": "p1", "cwd": "/w/y", "toolName": "bash", "toolArgs": "{\"command\": \"ls -la\"}"},
    ],
    ("antigravity", "v1_5", "PreToolUse"): [
        {"conversationId": "g1", "workspacePaths": ["/w/z"], "toolCall": {"name": "run_command", "args": {"CommandLine": "make"}}},
    ],
}

TEXTS = [
    "", "   ", "한 줄", "# 제목\n본문", "1. 첫째 항목입니다\n2. 둘째", "```\ncode only\n```", "| 표 | 만 |",
    "**굵게** 시작하고 `코드`도 있는 줄", "- 목록 > 인용", "아주 " * 80 + "끝. 다음 문장", "첫 문장이 길어요. " * 20,
    "줄\r\n바꿈\r여러" + chr(0x2028) + "종류", "탭\t과   여러  공백", "이모지 😀 와 결합 문자 é", "> 인용으로 시작\n\n다음 문단",
    "Done! 끝났어요? 네.", "숫자 12. 로 시작하지 않는 줄", "12. 번호 매긴 줄",
]

TOOLS = [
    ("Bash", {"command": "ls -la ~/work", "description": "목록"}),
    ("Bash", {"command": "echo 'a'\n  echo b"}),
    ("shell", {"cmd": ["git", "status"]}),
    ("run_command", {"CommandLine": "make test"}),
    ("Read", {"file_path": "/Users/tester/a/b.txt"}),
    ("Write", {"file_path": "/tmp/x", "content": "y"}),
    ("NotebookEdit", {"notebook_path": "/Users/tester/n.ipynb"}),
    ("Edit", {}),
    ("WebFetch", {"url": "https://example.com/" + "a" * 300}),
    ("WebSearch", {"query": "q"}),
    ("mcp__srv__do__thing", {"a": [1, 2.0, {"b": None}], "c": "\"따옴표\"\n\t"}),
    ("Custom", {"k": "v", "nested": {"z": 1, "a": 2}}),
    ("Glob", "not a dict"),
]


def main():
    cases = []
    for agent in hooks.AGENTS:
        for module in hooks.modules(agent):
            short = module.NAME.split("/")[1]
            events = list(module.EVENTS) + (["PreToolUse"] if agent == "antigravity" else [])
            for event in events:
                payloads = []
                sample = FIXTURES / agent / short / (event + ".json")
                if sample.exists():
                    payloads.append(json.loads(sample.read_text(encoding="utf-8")))
                payloads += EXTRA.get((agent, short, event), [])
                for payload in payloads:
                    wire = module.to_request(event, payload)
                    outputs = [module.to_output(event, payload, result) for result in RESULTS]
                    cases.append({"hook": module.NAME, "event": event, "payload": payload, "request": wire,
                                  "outputs": outputs})
            for event in getattr(module, "STATUS_EVENTS", {}):
                for payload in ({"session_id": "x", "sessionId": "x"}, {}):
                    update = module.to_status(event, payload)
                    cases.append({"hook": module.NAME, "event": event, "payload": payload,
                                  "status": list(update) if update else None})
    texts = [{"input": value, "clip": text.clip(value), "clip10": text.clip(value, 10), "headline": text.headline(value),
              "headline30": text.headline(value, 30), "summary": text.summarize_message(value),
              "full": text.full_text(value), "full20": text.full_text(value, 20)} for value in TEXTS]
    tools = [{"tool": tool, "input": inp, "summary": list(text.summarize_tool(tool, inp)),
              "detail": text.tool_detail(tool, inp)} for tool, inp in TOOLS]
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "hooks.json").write_text(json.dumps(cases, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    (OUT / "text.json").write_text(json.dumps({"texts": texts, "tools": tools}, ensure_ascii=False, indent=1) + "\n",
                                   encoding="utf-8")
    print("wrote %d hook cases, %d texts, %d tools to %s" % (len(cases), len(texts), len(tools), OUT))


if __name__ == "__main__":
    main()
