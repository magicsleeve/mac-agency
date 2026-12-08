import Foundation
import Testing
@testable import MacAgencyCore

/// 변환기·문구 요약의 기대값 (Golden/). Python 구현 시절에 그 결과로 만들어 고정해 둔 것이다.
/// 형식을 일부러 바꾸면 이 파일을 함께 고친다 (Python과 같은 결과를 냈던 기준).
let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")

func goldenFile(_ name: String) throws -> JSON {
    try JSON.parse(Data(contentsOf: golden.appendingPathComponent(name)))
}

/// make_golden.py와 같은 환경
let parityContext = Context(environment: ["MACAGENCY_LANG": "ko", "MACAGENCY_FRONTMOST": "",
                                          "MACAGENCY_HOME": "/nonexistent/macagency", "COPILOT_HOME": "/nonexistent/copilot"],
                            home: "/Users/tester", executable: "/nonexistent/macagency-hook")

extension JSONObject {
    func dumps() -> String { JSON.object(self).dumps() }
}

@Test func hookRequestsAndOutputsMatchPython() throws {
    let cases = try goldenFile("hooks.json").array ?? []
    #expect(cases.count > 20)
    let results = ["allow", "always", "deny", "reply", "reply", "click", "dismissed", "timeout", "cancelled"]
    let texts = ["", "", "", "  다음 지시\n둘째 줄 ", "  ", "", "", "", ""]
    for item in cases {
        let hook = item["hook"]?.string ?? ""
        let event = item["event"]?.string ?? ""
        let payload = item["payload"]?.object ?? [:]
        let module = try #require(Hooks.load(hook), "\(hook)")
        let label = "\(hook) \(event) \(payload.dumps())"
        if let status = item["status"] {
            let update = module.toStatus(event, payload)
            let actual: JSON = update.map { [.string($0.session), .string($0.status)] } ?? .null
            #expect(actual == status, "\(label)")
            continue
        }
        let wire = try module.toRequest(event, payload, parityContext)
        #expect((wire ?? .null) == (item["request"] ?? .null),
                "\(label)\nswift:  \((wire ?? .null).dumps())\npython: \((item["request"] ?? .null).dumps())")
        if let wire { _ = try ProtocolV1.decode(wire) }  // 변환기 출력이 프로토콜에 맞는지
        for (index, expected) in (item["outputs"]?.array ?? []).enumerated() {
            let result: JSONObject = ["protocol": 1, "outcome": .string(results[index]), "text": .string(texts[index]),
                                      "source": "notification", "reason": ""]
            let output = module.toOutput(event, payload, result, parityContext) ?? .null
            #expect(output == expected, "\(label) \(results[index])")
        }
    }
}

@Test func textHelpersMatchPython() throws {
    let data = try goldenFile("text.json")
    for item in data["texts"]?.array ?? [] {
        let input = item["input"]?.string ?? ""
        #expect(Summary.clip(input) == item["clip"]?.string, "clip \(input)")
        #expect(Summary.clip(input, 10) == item["clip10"]?.string, "clip10 \(input)")
        #expect(Summary.headline(input) == item["headline"]?.string, "headline \(input)")
        #expect(Summary.headline(input, 30) == item["headline30"]?.string, "headline30 \(input)")
        #expect(Summary.summarizeMessage(input) == item["summary"]?.string, "summary \(input)")
        #expect(Summary.fullText(input) == item["full"]?.string, "full \(input)")
        #expect(Summary.fullText(input, 20) == item["full20"]?.string, "full20 \(input)")
    }
    for item in data["tools"]?.array ?? [] {
        let tool = item["tool"]?.string ?? ""
        let input = item["input"] ?? .null
        let (subtitle, body) = Summary.summarizeTool(tool, input, parityContext)
        #expect([JSON.string(subtitle), .string(body)] == item["summary"]?.array, "summary \(tool)")
        #expect(Summary.toolDetail(tool, input) == item["detail"]?.string, "detail \(tool)")
    }
}

@Test func jsonRoundTripsLikePython() throws {
    let esc = "\\" + "u"
    let text = "{\"b\": 1, \"a\": [1.5, true, null, \"x\\n\\\"y\(esc)00e9\(esc)d83d\(esc)de00\"], \"c\": {}, \"d\": [], \"e\": 1e-05, \"f\": 10.0}"
    let value = try JSON.parse(text)
    #expect(value.object?.keys == ["b", "a", "c", "d", "e", "f"])
    #expect(value.dumps() == "{\"b\": 1, \"a\": [1.5, true, null, \"x\\n\\\"yé😀\"], \"c\": {}, \"d\": [], \"e\": 1e-05, \"f\": 10.0}")
    #expect(try JSON.parse("{\"a\": 1}") == JSON.parse("{\"a\": 1.0}"))
    #expect(try JSON.parse("{\"a\": 1, \"b\": 2}") == JSON.parse("{\"b\": 2, \"a\": 1}"))
    #expect(throws: JSONParseError.self) { try JSON.parse("{") }
}

@Test func evaluatedCommandUnquotesClaudeShell() {
    let line = #"/bin/zsh -c source x || true && eval 'python3 -c "print(['"'"'ps'"'"'])"' < /dev/null && pwd -P >| /tmp/c"#
    #expect(evaluatedCommand(line) == #"python3 -c "print(['ps'])""#)
    #expect(evaluatedCommand("/bin/zsh -c ls") == nil)
    #expect(sameCommand("cd '/w' && ls", "ls"))
    #expect(!sameCommand(nil, "ls"))
}

/// Claude 데스크톱 앱 세션의 승인 요청: 앱이 직접 알리므로 app_notifies를 붙인다 (완료는 그대로)
@Test func claudeDesktopPermissionIsMarkedAppNotifies() throws {
    let payload: JSONObject = ["session_id": "s1", "cwd": "/tmp/demo", "tool_name": "Bash", "tool_input": ["command": "ls"]]
    let terminal = Sandbox().ctx
    #expect(try ClaudeV2_1().toRequest("PermissionRequest", payload, terminal)?["app_notifies"] == nil)
    for env in [["CLAUDE_CODE_ENTRYPOINT": "claude-desktop"], ["__CFBundleIdentifier": "com.anthropic.claudefordesktop"]] {
        let desktop = Sandbox(env).ctx
        let wire = try #require(try ClaudeV2_1().toRequest("PermissionRequest", payload, desktop))
        #expect(wire["app_notifies"] == true)
        #expect(try ProtocolV1.decode(wire).appNotifies)
        #expect(try ClaudeV2_1().toRequest("Stop", ["session_id": "s1"], desktop)?["app_notifies"] == nil)
    }
}

/// 서브에이전트의 승인 요청은 훅이 끝나야 터미널 프롬프트가 뜬다: 보고 있으면 바로 넘기고, 돌아오면 거둔다
@Test func subagentPermissionDoesNotHoldTerminalPrompt() throws {
    let ctx = Sandbox().ctx
    var payload: JSONObject = ["session_id": "s1", "cwd": "/tmp/demo", "transcript_path": "/tmp/t.jsonl",
                               "tool_name": "Bash", "tool_input": ["command": "ls", "description": "목록"]]
    let main = try #require(try ClaudeV2_1().toRequest("PermissionRequest", payload, ctx))
    #expect(main["focus"] == "defer")
    #expect(main["cancel_on_focus"] == false)
    payload["agent_id"] = "a1"
    payload["agent_type"] = "Explore"
    let sub = try #require(try ClaudeV2_1().toRequest("PermissionRequest", payload, ctx))
    #expect(sub["focus"] == "skip")
    #expect(sub["cancel_on_focus"] == true)
    #expect(sub["subtitle"] == "서브에이전트(Explore) · 목록")
}
