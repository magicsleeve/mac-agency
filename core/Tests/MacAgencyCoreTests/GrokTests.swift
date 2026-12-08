import Foundation
import Testing
@testable import MacAgencyCore

/// Grok CLI 2.0.7 문서(~/.grok/docs/user-guide/10-hooks.md) 기준 입력. 실측 입력은 아직 없다
@Suite struct GrokTests {
    let grok = GrokV2()

    @Test func stopShowsLastMessageAndReplies() throws {
        let ctx = Sandbox().ctx
        let stop: JSONObject = ["hookEventName": "stop", "hook_event_name": "Stop", "sessionId": "g-1", "session_id": "g-1",
                                "cwd": "/tmp/demo", "reason": "end_turn", "stopHookActive": false,
                                "lastAssistantMessage": "테스트를 고쳤어요.\n모두 통과합니다.",
                                "last_assistant_message": "테스트를 고쳤어요.\n모두 통과합니다."]
        let request = try ProtocolV1.decode(try #require(try grok.toRequest("Stop", stop, ctx)))
        #expect(request.kind == "stop" && request.agent == "grok" && request.session == "g-1")
        #expect(request.title == "Grok · demo" && request.body.hasPrefix("테스트를 고쳤어요."))
        #expect(request.detail == "테스트를 고쳤어요.\n모두 통과합니다.")
        #expect(request.actions == ["reply"] && request.wait && request.focus == "skip" && request.cancelOnFocus)
        #expect(grok.toOutput("Stop", stop, ["outcome": "reply", "text": " 다음 "], ctx) == ["decision": "block", "reason": "다음"])
        #expect(grok.toOutput("Stop", stop, ["outcome": "dismissed", "text": ""], ctx) == nil)
        // 세션 종료 때의 Stop, 서브에이전트 안의 Stop은 알리지 않는다
        var closing = stop
        closing["reason"] = "channel_closed"
        #expect(try grok.toRequest("Stop", closing, ctx) == nil)
        var sub = stop
        sub["subagentType"] = "explore"
        #expect(try grok.toRequest("Stop", sub, ctx) == nil)
    }

    /// 승인 프롬프트가 떴을 때의 Notification: 알림만 띄우고 기다리지 않는다
    @Test func permissionPromptNotifiesOnly() throws {
        let ctx = Sandbox().ctx
        let notice: JSONObject = ["hook_event_name": "Notification", "session_id": "g-1", "cwd": "/tmp/demo",
                                  "notificationType": "permission_prompt", "notification_type": "permission_prompt",
                                  "message": "Grok needs your permission to use run_terminal_command"]
        let request = try ProtocolV1.decode(try #require(try grok.toRequest("Notification", notice, ctx)))
        #expect(request.kind == "permission" && !request.wait && request.actions.isEmpty && request.focus == "skip")
        #expect(request.body == "Grok needs your permission to use run_terminal_command")
        var idle = notice
        idle["notification_type"] = "idle_prompt"
        #expect(try grok.toRequest("Notification", idle, ctx) == nil)
        #expect(grok.toOutput("Notification", notice, ["outcome": "click", "text": ""], ctx) == nil)
    }

    @Test func statusEventsAndVersion() {
        #expect(grok.toStatus("SessionStart", ["session_id": "s", "cwd": "/tmp/demo"])! == ("s", "started"))
        #expect(grok.toStatus("UserPromptSubmit", ["sessionId": "s"])! == ("s", "working"))
        #expect(grok.toStatus("SessionEnd", ["session_id": "s"])! == ("s", "ended"))
        #expect(grok.toStatus("PostToolUse", ["session_id": "child", "subagentType": "explore"]) == nil)
        #expect(Hooks.resolve("grok", "grok 2.0.7 (11c359439e88, public 1.0.98) [unified]")?.name == "grok/v2")
    }

    /// Grok은 ~/.claude/settings.json의 Claude 훅도 실행한다: Grok이 부른 Claude 훅은 아무것도 하지 않는다
    @Test func claudeHookInsideGrokDoesNothing() throws {
        let box = Sandbox()
        var ctx = box.ctx
        ctx.environment["GROK_HOOK_EVENT"] = "session_start"
        let input = Data(#"{"session_id": "g-1", "hook_event_name": "SessionStart", "cwd": "/tmp/demo"}"#.utf8)
        #expect(HookRunner.run(hook: "claude/v2_1", event: "SessionStart", input: input, ctx) == nil)
        #expect(listDirectory(ctx.stateHome + "/sessions").isEmpty)
        // Grok 자신의 훅은 그대로
        _ = HookRunner.run(hook: "grok/v2", event: "SessionStart", input: input, ctx)
        #expect(!listDirectory(ctx.stateHome + "/sessions").isEmpty)
    }

    @Test func quotaFromGrokUsage() throws {
        let data = try #require(GrokQuota.parse(["status": "ok", "plan": "Free", "period": .null, "usedPercent": 60.0,
                                                 "resetsAt": "2027-01-02T17:36:50Z", "payAsYouGo": ["mode": "disabled"]]))
        #expect(data["used_percent"]?.double == 60 && data["plan"] == "Free")
        #expect(GrokQuota.parse(["status": "error"]) == nil)
        let box = Sandbox()
        let now = Files.now
        box.write("home/usage/grok-cli.json", ["data": .object(data), "fetched_at": .double(now)])
        let row = try #require(Usage.grok(now: now, box.ctx).first)
        #expect(row["percent"]?.double == 60 && row["note"] == "Free")
        #expect(row["resets_at"]?.double == Usage.parseDate("2027-01-02T17:36:50Z"))
        box.write("home/usage/grok-cli.json", ["error": "login-needed", "fetched_at": .double(now)])
        #expect(Usage.grok(now: now, box.ctx).first?["note"] == "grok 로그인이 필요해요")
    }

    /// 사용 한도(StopFailure rate_limit): 알리고 메뉴 사용량 맨 위에 남긴다. 다음 정상 완료에서 지운다
    @Test func rateLimitIsShownUntilNextTurn() throws {
        let box = Sandbox()
        let details = #"Rate limited: {\n  "message": "You've hit your usage limit: Get Cursor Pro for more Agent usage.",\n  "limitHit": {"title": "x"}}"#
        let failure: JSONObject = ["hook_event_name": "StopFailure", "session_id": "g-1", "cwd": "/tmp/demo",
                                   "error": "rate_limit", "errorDetails": .string(details), "error_details": .string(details)]
        let request = try ProtocolV1.decode(try #require(try grok.toRequest("StopFailure", failure, box.ctx)))
        #expect(!request.wait && request.body == "You've hit your usage limit: Get Cursor Pro for more Agent usage.")
        let now = Files.now
        box.write("home/usage/grok-cli.json", ["data": ["used_percent": 60.0, "plan": "Free"], "fetched_at": .double(now)])
        let rows = Usage.grok(now: now, box.ctx)
        #expect(rows.count == 2 && rows[0]["value"] == "사용 한도에 도달했어요" && rows[1]["percent"]?.double == 60)
        var other = failure
        other["error"] = "server_error"
        #expect(try grok.toRequest("StopFailure", other, box.ctx) == nil)
        _ = try grok.toRequest("Stop", ["session_id": "g-1", "cwd": "/tmp/demo", "reason": "end_turn"], box.ctx)
        #expect(Usage.grok(now: now, box.ctx).count == 1)
    }

    @Test func installerWritesOwnHookFileAndRemovesIt() throws {
        let t = InstallBox(versions: ["grok": "grok 2.0.7 (11c359439e88, public 1.0.98) [unified]"])
        let first = try t.installer.installAgent("grok", dryRun: false, replaceClaudebar: false)
        #expect(first["status"]?.string == "written" && first["hook"]?.string == "grok/v2")
        let data = t.read(".grok/hooks/macagency.json")
        let hooks = data["hooks"]?.object ?? [:]
        #expect(Set(hooks.keys) == ["Stop", "Notification", "StopFailure", "SessionStart", "UserPromptSubmit", "PostToolUse", "SessionEnd"])
        #expect(hooks["Notification"]?.array?.first?["matcher"] == "permission_prompt")
        let stop = try #require(hooks["Stop"]?.array?.first?["hooks"]?.array?.first)
        #expect(stop["timeout"] == 1800 && stop["command"]?.string?.hasSuffix("macagency-hook --hook grok/v2 --event Stop") == true)
        #expect(try t.installer.installAgent("grok", dryRun: false, replaceClaudebar: false)["status"]?.string == "unchanged")
        // MCP: grok mcp add macagency -- <cli> mcp --agent grok
        #expect(t.calls.contains { $0.count > 3 && Array($0[1...3]) == ["mcp", "add", "macagency"] && $0.last == "grok" })
        _ = try t.installer.uninstallAgent("grok", dryRun: false)
        #expect(!Files.exists(t.home + "/.grok/hooks/macagency.json"))
    }
}
