import Foundation
import Testing
@testable import MacAgencyCore

/// Kiro CLI 3.8.1 실측 입력(2026-12-08, 경로·세션 ID만 바꿈)
@Suite struct KiroTests {
    let kiro = KiroV3()
    let permission: JSONObject = [
        "session_id": "sess_demo", "hook_event_name": "PermissionRequest", "cwd": "/tmp/demo", "tool_name": "execute_bash",
        "tool_input": ["command": "mkdir -p probe && echo hi > probe/a.txt && rm -rf probe",
                       "description": "Create, write, and remove probe directory"],
        "permission": ["capability": "shell", "resource": "mkdir -p probe && echo hi > probe/a.txt && rm -rf probe",
                       "command": "mkdir -p probe && echo hi > probe/a.txt && rm -rf probe"],
    ]

    @Test func permissionRequestIsHandedOffToKiroPrompt() throws {
        let ctx = Sandbox().ctx
        let wire = try #require(try kiro.toRequest("PermissionRequest", permission, ctx))
        let request = try ProtocolV1.decode(wire)
        #expect(request.kind == "permission" && request.agent == "kiro" && request.session == "sess_demo")
        #expect(request.title == "Kiro · demo")
        #expect(request.subtitle == "Create, write, and remove probe directory")
        #expect(request.body == "$ mkdir -p probe && echo hi > probe/a.txt && rm -rf probe")
        #expect(request.actions == ["allow", "deny"])
        // Kiro 프롬프트는 훅이 끝나야 뜬다: 보고 있으면 바로 넘기고, 돌아오면 거두고, 넘길 땐 카드로 알린다
        #expect(request.focus == "skip" && request.cancelOnFocus && request.handoff && request.wait)
        #expect(request.log["capability"] == "shell")
    }

    @Test func permissionDecisionUsesHookSpecificOutput() {
        let ctx = Sandbox().ctx
        func output(_ outcome: String) -> JSON? {
            kiro.toOutput("PermissionRequest", permission, ["protocol": 1, "outcome": .string(outcome), "text": "",
                                                            "source": "notification", "reason": ""], ctx)
        }
        #expect(output("allow") == ["hookSpecificOutput": ["decision": ["behavior": "allow"]]])
        #expect(output("deny")?["hookSpecificOutput"]?["decision"]?["behavior"] == "deny")
        #expect(output("deny")?["hookSpecificOutput"]?["decision"]?["message"]?.string?.isEmpty == false)
        for outcome in ["click", "dismissed", "timeout", "cancelled", "skipped"] { #expect(output(outcome) == nil) }  // Kiro 프롬프트로
    }

    /// 완료: Kiro가 훅보다 먼저 남기는 messages.jsonl의 마지막 assistant 기록을 본문으로, 답장은 decision:block
    @Test func stopShowsLastMessageAndReplies() throws {
        let box = Sandbox()
        let stop: JSONObject = ["session_id": "sess_demo", "hook_event_name": "Stop", "cwd": "/tmp/demo", "running_jobs": []]
        let empty = try ProtocolV1.decode(try #require(try kiro.toRequest("Stop", stop, box.ctx)))
        #expect(empty.body == I18n.t("finished", box.ctx) && empty.actions == ["reply"] && empty.wait)
        let records: [JSON] = [
            ["id": "1-say", "payload": ["type": "assistant", "content": "이전 답", "operationType": "Say"]],
            ["id": "2", "payload": ["type": "ContextualHookInvoked", "name": "x"]],
            ["id": "3-say", "payload": ["type": "assistant", "content": "명령을 실행했습니다.\n결과는 정상입니다.", "operationType": "Say"]],
            ["id": "4", "payload": ["type": "session_metadata", "key": "contextUsage"]],
            ["id": "5", "payload": ["type": "turn_end", "stopReason": "end_turn"]],
        ]
        let path = box.base + "/user/.kiro/sessions/d744a92472255290/sess_demo/messages.jsonl"
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try (records.map { $0.dumps() }.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        let request = try ProtocolV1.decode(try #require(try kiro.toRequest("Stop", stop, box.ctx)))
        #expect(request.body.hasPrefix("명령을 실행했습니다."))
        #expect(request.detail == "명령을 실행했습니다.\n결과는 정상입니다.")
        #expect(request.focus == "skip" && request.cancelOnFocus)
        let reply: JSONObject = ["outcome": "reply", "text": "  다음 지시 "]
        #expect(kiro.toOutput("Stop", stop, reply, box.ctx) == ["decision": "block", "reason": "다음 지시"])
        #expect(kiro.toOutput("Stop", stop, ["outcome": "dismissed", "text": ""], box.ctx) == nil)
        #expect(KiroV3.messagesPath("../x", box.ctx) == nil)
    }

    /// 사용량: 이번 달(UTC) usage_summary 크레딧 합계. 지난달 기록·다른 종류 기록은 빼고 %는 없다
    @Test func usageSumsCreditsThisMonth() throws {
        let box = Sandbox()
        let now = Usage.parseDate("2026-12-08T15:00:00+00:00")!
        func write(_ session: String, _ records: [JSON]) throws {
            let path = box.base + "/user/.kiro/sessions/ws1/\(session)/messages.jsonl"
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try (records.map { $0.dumps() }.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        func summary(_ when: String, _ usage: Double) -> JSON {
            ["timestamp": .string(when), "payload": ["type": "usage_summary",
                                                     "promptTurnSummaries": [["unit": "credit", "usage": .double(usage)]]]]
        }
        try write("sess_a", [summary("2026-11-30T23:00:00Z", 5), summary("2026-12-01T01:00:00Z", 0.25),
                             ["timestamp": "2026-12-02T00:00:00Z", "payload": ["type": "session_metadata", "key": "creditSplit",
                                                                                "value": ["main": 9]]]])
        try write("sess_b", [summary("2026-12-07T10:00:00Z", 1.5)])
        let rows = Usage.kiroLocal(now: now, box.ctx)
        #expect(rows.count == 1)
        #expect(rows[0]["value"]?.string == "이번 달 1.75 크레딧")
        #expect(rows[0]["percent"] == .null)
        #expect(rows[0]["as_of"]?.double == Usage.parseDate("2026-12-07T10:00:00+00:00"))
        // 설정을 끄면 로컬 합계만
        try UserSettings.set("usage.kiro_cli", "false", box.ctx)
        #expect(Usage.kiro(now: now, box.ctx).first?["value"]?.string == "이번 달 1.75 크레딧")
    }

    /// kiro-cli chat --no-interactive --output-format stream-json "/usage" 실측 출력 (3.9.0)
    @Test func quotaFromKiroCLI() throws {
        let output = [
            #"{"type":"runStarted","data":{"payloadSchema":"acp","acpProtocolVersion":1,"engine":"v2"}}"#,
            #"{"type":"sessionUpdate","data":{"sessionId":"296d37ee-b6ec","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"x"}}}}"#,
            #"{"type":"runFinished","data":{"sessionId":"296d37ee-b6ec","status":"success","stopReason":"end_turn","finalText":"Estimated Usage | resets on 2027-01-01 | KIRO FREE\nCredits (1.67 of 50 covered in plan), 3.3%\nManage your plan at https://app.kiro.dev/account/usage\n","finalTextTruncated":false}}"#,
        ].joined(separator: "\n")
        let finished = try #require(KiroQuota.finished(output))
        #expect(finished.session == "296d37ee-b6ec")
        let data = try #require(KiroQuota.parse(finished.text))
        #expect(data["used"]?.double == 1.67 && data["total"]?.double == 50 && data["percent"]?.double == 3.3)
        #expect(data["reset"] == "2027-01-01" && data["plan"] == "KIRO FREE")
        #expect(KiroQuota.parse("Credits (1,234.5 of 2,000 covered in plan)")?["used"]?.double == 1234.5)
        #expect(KiroQuota.parse("no usage here") == nil)

        // 캐시가 있으면 한도 줄(%·초기화일·요금제)로 보여 준다
        let box = Sandbox()
        let now = Files.now
        box.write("home/usage/kiro-cli.json", ["data": .object(data), "fetched_at": .double(now)])
        let row = try #require(Usage.kiro(now: now, box.ctx).first)
        #expect(row["percent"]?.double == 3.3 && row["value"] == "1.67 / 50 크레딧" && row["note"] == "KIRO FREE")
        #expect(row["resets_at"]?.double == Usage.parseDate("2027-01-01"))
        // 가져오지 못했으면 로컬 합계에 이유를 붙인다
        box.write("home/usage/kiro-cli.json", ["error": "login-needed", "fetched_at": .double(now)])
        #expect(Usage.kiro(now: now, box.ctx).first?["note"] == "kiro-cli login이 필요해요")

        // 실행이 남긴 빈 세션 기록만 지운다
        let cli = box.base + "/user/.kiro/sessions/cli/"
        try FileManager.default.createDirectory(atPath: cli, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: cli + "empty-1.jsonl", contents: Data())
        FileManager.default.createFile(atPath: cli + "empty-1.json", contents: Data("{}".utf8))
        FileManager.default.createFile(atPath: cli + "real-2.jsonl", contents: Data("{}\n".utf8))
        FileManager.default.createFile(atPath: cli + "real-2.json", contents: Data("{}".utf8))
        KiroQuota.cleanup("empty-1", box.ctx)
        KiroQuota.cleanup("real-2", box.ctx)
        KiroQuota.cleanup("../x", box.ctx)
        #expect(!Files.exists(cli + "empty-1.json") && Files.exists(cli + "real-2.json"))
    }

    @Test func statusEvents() {
        #expect(kiro.toStatus("SessionStart", ["session_id": "s", "cwd": "/tmp/demo"])! == ("s", "started"))
        #expect(kiro.toStatus("UserPromptSubmit", ["session_id": "s", "prompt": "hi"])! == ("s", "working"))
        #expect(kiro.toStatus("PostToolUse", ["session_id": "s", "tool_name": "execute_bash"])! == ("s", "working"))
        #expect(kiro.toStatus("SessionEnd", ["session_id": "s", "reason": "shutdown"])! == ("s", "ended"))
        #expect(kiro.toStatus("Stop", [:]) == nil)
        #expect(Hooks.resolve("kiro", "kiro-cli 3.8.1")?.name == "kiro/v3")
        #expect(Hooks.resolve("kiro", "kiro-cli 3.3.0") == nil)  // PermissionRequest는 3.4부터
    }

    @Test func installerWritesOwnHookFileAndRemovesIt() throws {
        let t = InstallBox(versions: ["kiro": "kiro-cli 3.8.1"])
        let first = try t.installer.installAgent("kiro", dryRun: false, replaceClaudebar: false)
        #expect(first["status"]?.string == "written" && first["hook"]?.string == "kiro/v3")
        let data = t.read(".kiro/hooks/macagency.json")
        #expect(data["version"] == "v1")
        let hooks = data["hooks"]?.array ?? []
        #expect(hooks.compactMap { $0["trigger"]?.string } == ["PermissionRequest", "Stop", "SessionStart", "UserPromptSubmit",
                                                               "PostToolUse", "SessionEnd"])
        let permission = try #require(hooks.first)
        #expect(permission["name"] == "macagency-PermissionRequest" && permission["matcher"] == "*" && permission["timeout"] == 1800)
        #expect(hooks[1]["timeout"] == 1800)  // Stop도 답장을 기다린다
        #expect(permission["action"]?["type"] == "command")
        #expect(permission["action"]?["command"]?.string?.hasSuffix("macagency-hook --hook kiro/v3 --event PermissionRequest") == true)
        #expect(try t.installer.installAgent("kiro", dryRun: false, replaceClaudebar: false)["status"]?.string == "unchanged")
        #expect(Installer.installedCommands(data, "kiro").count == hooks.count)
        #expect(!t.installer.doctor().contains { $0.subject == "kiro" && $0.level == "error" })
        // MCP: kiro-cli mcp add --name macagency --scope global --command <cli> --args [...]
        #expect(t.calls.contains { $0.count > 3 && Array($0[1...3]) == ["mcp", "add", "--name"] && $0.last == #"["mcp", "--agent", "kiro"]"# })

        // 다른 사람이 같은 파일에 넣은 훅은 남긴다
        var mixed = data
        mixed["hooks"] = .array(hooks + [["name": "other", "trigger": "Stop", "action": ["type": "command", "command": "echo hi"]]])
        t.write(".kiro/hooks/macagency.json", .object(mixed))
        _ = try t.installer.uninstallAgent("kiro", dryRun: false)
        #expect(t.read(".kiro/hooks/macagency.json")["hooks"]?.array?.count == 1)
        // 우리 것만 남았으면 파일을 지운다
        _ = try t.installer.installAgent("kiro", dryRun: false, replaceClaudebar: false)
        t.write(".kiro/hooks/macagency.json", .object(data))
        _ = try t.installer.uninstallAgent("kiro", dryRun: false)
        #expect(!Files.exists(t.home + "/.kiro/hooks/macagency.json"))
    }
}

/// 사용량을 가져오려고 띄운 에이전트 명령 안에서 도는 훅은 알림·기록 없이 끝난다 (Kiro 3.10이 V3로 돌며 Stop 훅을 실행했다)
@Test func hooksInsideOwnUsageCommandDoNothing() {
    let box = Sandbox(output: "dismissed")  // 표식이 없는 쪽은 알림을 닫아 바로 끝낸다
    var ctx = box.ctx
    ctx.environment = CommandQuota.environment(box.ctx)
    let stop: JSON = ["session_id": "s1", "cwd": "/tmp/demo", "hook_event_name": "Stop"]
    ctx.environment["MACAGENCY_FRONTMOST"] = "com.other.app"  // 터미널을 보고 있지 않다: 표식이 없으면 알림을 띄운다
    #expect(HookRunner.run(hook: "kiro/v3", event: "Stop", input: Data(stop.dumps().utf8), ctx) == nil)
    #expect(box.log.isEmpty)
    #expect(box.banners.isEmpty)
    var plain = box.ctx
    plain.environment["MACAGENCY_FRONTMOST"] = "com.other.app"
    _ = HookRunner.run(hook: "kiro/v3", event: "Stop", input: Data(stop.dumps().utf8), plain)
    #expect(!box.banners.isEmpty)  // 표식이 없으면 평소대로 알림
    #expect(!box.log.isEmpty)
}
