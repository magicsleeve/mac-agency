import Foundation
import Testing
@testable import MacAgencyCore

@Suite struct MenuTests {
    func entry(_ id: String, session: String, kind: String = "permission", pid: Int = Int(getpid()), created: Double) -> JSON {
        ["schema": 1, "id": .string(id), "agent": "claude", "session": .string(session), "kind": .string(kind),
         "created": .double(created), "cwd": "/w/proj", "project": "proj", "title": "Claude · proj", "subtitle": "명령 실행",
         "body": "$ ls", "detail": "", "actions": kind == "stop" ? ["reply"] : ["allow", "deny"], "pid": .int(pid),
         "target_bundle": .string(Sandbox.terminal)]
    }

    @Test func pendingDropsDeadOwnersAndSortsByAge() {
        let box = Sandbox()
        box.write("pending/b.json", entry("b", session: "s1", created: 20))
        box.write("pending/a.json", entry("a", session: "s1", kind: "stop", created: 10))
        box.write("pending/dead.json", entry("dead", session: "s2", pid: 999_999, created: 5))
        box.write("pending/bad.json", ["id": "../x"])
        #expect(Pending.load(box.ctx).map { $0["id"]?.string } == ["a", "b"])
        #expect(!Files.exists(box.base + "/pending/dead.json") && !Files.exists(box.base + "/pending/bad.json"))
    }

    @Test func respondValidatesActions() throws {
        let box = Sandbox()
        box.write("pending/a.json", entry("a", session: "s1", kind: "stop", created: 1))
        #expect(throws: CommandError.self) { try Pending.writeResponse("a", "allow", box.ctx) }
        #expect(throws: CommandError.self) { try Pending.writeResponse("a", "reply", text: "  ", box.ctx) }
        try Pending.respond("a", "reply", text: "", box.ctx)  // 빈 답장은 취소
        #expect(!Files.exists(box.base + "/pending/a.response"))
        try Pending.respond("a", "reply", text: "다음", box.ctx)
        #expect(box.read("pending/a.response") == ["schema": 1, "action": "reply", "text": "다음"])
        #expect(throws: CommandError.self) { try Pending.writeResponse("a", "dismiss", box.ctx) }  // 이미 응답함
    }

    @Test func pinsShowSessionState() throws {
        let box = Sandbox()
        box.write("pending/a.json", entry("a", session: "waiting", kind: "stop", created: 2))
        box.write("pending/b.json", entry("b", session: "waiting", created: 3))
        try Pins.addFromRequest("a", box.ctx)
        Pins.add("claude", "idle", project: "idle", cwd: "/w/idle", targetBundle: nil, box.ctx)
        Sessions.setStatus("claude", "idle", "stop", process: nil, box.ctx)
        Pins.add("claude", "busy", project: "", cwd: "", targetBundle: nil, box.ctx)
        let pins = Pins.forAgent("claude", Pending.load(box.ctx), box.ctx)
        #expect(pins.map { $0["status"]?.string } == ["permission", "stop", "none"])  // 승인 대기가 먼저
        #expect(pins[0]["pending_id"]?.string == "b")
        Sessions.setStatus("claude", "idle", "ended", process: nil, box.ctx)  // 세션 종료 → 고정 해제
        #expect(Pins.load(box.ctx).count == 2)
    }

    @Test func expiredRequestsWaitUntilSessionMovesOn() {
        let box = Sandbox()
        var asked = request()
        asked.session = "s-exp"
        Sessions.record(asked, "permission", expired: "timeout", box.ctx)
        #expect(Sessions.expiredRequests("codex", box.ctx).map { $0["session"]?.string } == ["s-exp"])
        Sessions.setStatus("codex", "s-exp", "working", process: nil, box.ctx)  // 상태 훅이 기록을 새로 쓴다
        #expect(Sessions.expiredRequests("codex", box.ctx).isEmpty)
    }

    @Test func agentOrderFromSettings() throws {
        let box = Sandbox()
        #expect(UserSettings.agentOrder(UserSettings.load(box.ctx)) == UserSettings.defaultAgentOrder)
        try UserSettings.set("agents.order", "kiro, codex", box.ctx)
        let values = UserSettings.load(box.ctx)
        #expect(values["agents.order"] == "kiro,codex")
        #expect(UserSettings.agentOrder(values) == ["kiro", "codex", "claude", "copilot", "antigravity"])  // 빠진 건 뒤에
        #expect(throws: CommandError.self) { try UserSettings.set("agents.order", "codex,grok", box.ctx) }
        #expect(throws: CommandError.self) { try UserSettings.set("agents.order", "codex,codex", box.ctx) }
        // 메뉴도 같은 순서
        box.write("pending/a.json", entry("a", session: "s1", created: 1))
        var other = entry("b", session: "s2", created: 2).object!
        other["agent"] = "kiro"
        box.write("pending/b.json", .object(other))
        let ids = (MenuState.build(box.ctx).object?["agents"]?.array ?? []).compactMap { $0.object?["id"]?.string }
        #expect(ids.firstIndex(of: "kiro")! < ids.firstIndex(of: "claude")!)
    }

    @Test func menuHotkeySetting() throws {
        let box = Sandbox()
        #expect(UserSettings.load(box.ctx)["app.hotkey"] == "")
        #expect(try UserSettings.set("app.hotkey", "ctrl+opt:46:M", box.ctx)["app.hotkey"] == "ctrl+opt:46:M")
        #expect(try UserSettings.set("app.hotkey", "", box.ctx)["app.hotkey"] == "")
        for bad in ["shift:46:M", "ctrl:46", "ctrl+ctrl:46:M", "hyper:46:M", "ctrl:999:M"] {
            #expect(throws: CommandError.self) { try UserSettings.set("app.hotkey", bad, box.ctx) }
        }
    }

    @Test func settingsValidateAndReset() throws {
        let box = Sandbox()
        #expect(try UserSettings.set("app.width", "460", box.ctx)["app.width"] == 460)
        #expect(throws: CommandError.self) { try UserSettings.set("app.width", "500", box.ctx) }
        #expect(throws: CommandError.self) { try UserSettings.set("nope", "1", box.ctx) }
        #expect(throws: CommandError.self) { try UserSettings.set("launch.terminal", "  ", box.ctx) }
        #expect(try UserSettings.set("focus.return_delay_seconds", "2.345", box.ctx)["focus.return_delay_seconds"] == 2.35)
        #expect(box.read("home/settings.json")?["values"]?.object?.keys.sorted() == ["app.width", "focus.return_delay_seconds"])
        try UserSettings.reset(box.ctx)
        #expect(UserSettings.load(box.ctx)["app.width"] == 380)
    }

    @Test func usageFromLocalFiles() {
        let box = Sandbox(["CODEX_HOME": "", "COPILOT_HOME": ""])
        box.write("home/usage/claude.json", ["captured_at": 100, "rate_limits": [
            "five_hour": ["used_percentage": 12.5, "resets_at": 1_796_110_000],
            "seven_day": ["used_percentage": 40, "resets_at": "2026-12-05T00:00:00Z"]]])
        let claude = Usage.forAgent("claude", box.ctx)
        #expect(claude.map { $0["label"]?.string } == ["세션", "주간"])
        #expect(claude[1]["resets_at"]?.double == 1_796_428_800)
        box.write("user/.codex/sessions/2026/12/01/rollout-1.jsonl", ["timestamp": "2026-12-01T09:00:00.123Z",
            "payload": ["rate_limits": ["primary": ["used_percent": 7, "window_minutes": 300], "secondary": ["used_percent": 33, "window_minutes": 600]]]])
        #expect(Usage.forAgent("codex", box.ctx).map { $0["label"]?.string } == ["세션", "10시간"])
        _ = try? UserSettings.set("usage.copilot_github", "false", box.ctx)
        box.write("user/.copilot/session-state/one/events.jsonl", ["data": ["accountingSnapshot": ["totalPremiumRequests": 5.5]]])
        #expect(Usage.forAgent("copilot", box.ctx).first?["value"]?.string == "이번 달 5.5회")
    }

    @Test func menuStateCarriesWarningsAndAgents() {
        let box = Sandbox()
        box.write("pending/a.json", entry("a", session: "s1", created: 1))
        box.write("home/installed.json", ["schema": 1, "macagency": "1.0.0", "agents": ["claude": ["hook": "claude/v9_9"]]])
        let state = MenuState.build(box.ctx)
        #expect(state["schema"] == 1 && state["pending_count"] == 1)
        let warnings = state["warnings"]?.array?.compactMap { $0.string } ?? []
        #expect(warnings.contains { $0.contains("claude/v9_9") })
        #expect(warnings.contains { $0.contains("MacAgency 1.0.0") })
        #expect(state["agents"]?.array?.first?["pending"]?.array?.first?["title"] == "명령 실행")
    }

    /// 설정에서 끈 에이전트는 메뉴에서 숨긴다
    @Test func disabledAgentIsHidden() throws {
        let box = Sandbox()
        box.write("home/installed.json", ["schema": 1, "agents": ["claude": ["hook": "claude/v2_1"], "codex": ["hook": "codex/v0_172"]]])
        func ids() -> [String] { MenuState.build(box.ctx)["agents"]?.array?.compactMap { $0["id"]?.string } ?? [] }
        #expect(ids().contains("claude"))
        _ = try UserSettings.set("agents.claude.enabled", "false", box.ctx)
        #expect(!ids().contains("claude"))
        #expect(ids().contains("codex"))
    }

    @Test func launchWritesScriptAndRunsTerminalCommand() throws {
        let box = Sandbox()
        let folder = box.base + "/work dir"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        _ = try UserSettings.set("launch.terminal", "printf '%s|' {agent} {command} {folder} > " + shellQuote(box.base + "/launched.txt"), box.ctx)
        let record = try Launch.launch("codex", folder, box.ctx)
        let deadline = Date().addingTimeInterval(5)
        while !Files.exists(box.base + "/launched.txt") && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        Thread.sleep(forTimeInterval: 0.1)
        let greeting = I18n.t("launch_greeting", box.ctx)
        #expect((try? String(contentsOfFile: box.base + "/launched.txt", encoding: .utf8)) == "codex|codex \(shellQuote(greeting))|\(folder)|")
        #expect(Launch.starting("codex", box.ctx).map { $0["id"] } == [record["id"] ?? .null])
        #expect(throws: CommandError.self) { try Launch.launch("antigravity", folder, box.ctx) }
        // 세션 시작 훅이 연결한다
        var linked = box.ctx
        linked.environment["MACAGENCY_LAUNCH"] = record["id"]?.string
        #expect(Launch.link("codex", "new-session", targetBundle: nil, linked))
        #expect(Pins.load(box.ctx).first?["session"] == "new-session")
        #expect(Sessions.current("codex", "new-session", box.ctx) == "working")  // 첫 지시에 답하는 중
        // 그 답의 완료만 한 번, 터미널을 보고 있어도 메뉴에 올린다
        #expect(Launch.takeGreeting("codex", "new-session", box.ctx))
        #expect(!Launch.takeGreeting("codex", "new-session", box.ctx))
        #expect(!Launch.takeGreeting("codex", "other-session", box.ctx))
    }
}

@Suite struct McpAndStatuslineTests {
    func rpc(_ agent: String, _ messages: [JSON], _ ctx: Context) -> [JSON] {
        var lines = messages.map { $0.dumps() }
        var output: [JSON] = []
        Mcp.serve(agent, ctx, readLine: { lines.isEmpty ? nil : lines.removeFirst() }, write: { text in
            if let reply = try? JSON.parse(text) { output.append(reply) }
        })
        return output
    }

    @Test func handshakeAndTools() {
        let box = Sandbox()
        let replies = rpc("claude", [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "nope"],
            ["jsonrpc": "2.0", "id": 4, "method": "initialize", "params": ["protocolVersion": "1999"]],
        ], box.ctx)
        #expect(replies.map { $0["id"] } == [1, 2, 3, 4])  // 알림에는 답하지 않는다
        #expect(replies[0]["result"]?["protocolVersion"] == "2025-03-26")
        #expect(replies[1]["result"]?["tools"]?.array?.map { $0["name"] } == ["pin_session", "unpin_session", "update_progress"])
        #expect(replies[2]["error"]?["code"] == -32601)
        #expect(replies[3]["result"]?["protocolVersion"] == .string(Mcp.supportedVersions[0]))
    }

    @Test func pinFindsSessionByAgentProcess() {
        let box = Sandbox(["MACAGENCY_AGENT_PID": "4242"])
        Sessions.setStatus("claude", "old", "working", process: 4242, box.ctx)
        Sessions.setStatus("claude", "other", "working", process: 999, box.ctx)
        Thread.sleep(forTimeInterval: 0.01)
        Sessions.setStatus("claude", "new", "stop", process: 4242, box.ctx)  // /clear 뒤 같은 프로세스의 새 세션
        let pinned = Mcp.handle("claude", ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "pin_session"]],
                                cwd: "/code/blog", box.ctx)
        #expect(pinned?["result"]?["isError"] == nil)
        #expect(Pins.load(box.ctx).map { [$0["session"], $0["project"], $0["target_bundle"]] } == [["new", "blog", .string(Sandbox.terminal)]])
        let unpinned = Mcp.handle("claude", ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "unpin_session"]],
                                  cwd: "/code/blog", box.ctx)
        #expect(unpinned?["result"]?["content"]?.array?.first?["text"]?.string?.hasPrefix("Unpinned") == true)
        let unknown = Mcp.handle("codex", ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "pin_session"]],
                                 cwd: "/", box.ctx)
        #expect(unknown?["result"]?["isError"] == true)
    }

    @Test func updateProgressPinsAndKeepsProgress() {
        let box = Sandbox(["MACAGENCY_AGENT_PID": "4242"])
        Sessions.setStatus("claude", "s1", "working", process: 4242, box.ctx)
        func call(_ arguments: JSON) -> JSON? {
            Mcp.handle("claude", ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                  "params": ["name": "update_progress", "arguments": arguments]], cwd: "/code/blog", box.ctx)
        }
        func progress() -> JSON? { Pins.forAgent("claude", [], box.ctx).first?["progress"] }

        #expect(call(["step": 1])?["result"]?["isError"] == true)  // task 필수
        #expect(Pins.load(box.ctx).isEmpty)
        #expect(call(["task": "테스트 작성", "step": 2, "total_steps": 5])?["result"]?["isError"] == nil)
        #expect(Pins.load(box.ctx).map { $0["session"] } == ["s1"])  // 고정한다
        #expect(progress()?["task"] == "테스트 작성" && progress()?["step"] == 2 && progress()?["total_steps"] == 5)
        #expect(progress()?["state"] == "running")

        // 다른 기록이 덮어써도 남고, 완료 표시 없이 작업이 끝나면 멈춤
        Sessions.setStatus("claude", "s1", "working", process: nil, box.ctx)
        #expect(progress()?["state"] == "running")
        Sessions.record(request("stop", agent: "claude"), "stop", expired: nil, box.ctx)  // request()의 세션은 s1
        #expect(progress()?["state"] == "stopped")

        // 마지막 단계면 완료, 완료는 새 지시를 받아도 그대로 남는다
        _ = call(["task": "끝", "step": 5, "total_steps": 5])
        #expect(progress()?["state"] == "done")
        Sessions.setStatus("claude", "s1", "working", process: nil, prompted: true, box.ctx)
        #expect(progress()?["state"] == "done")
        _ = call(["task": "다음 작업"])
        Sessions.setStatus("claude", "s1", "working", process: nil, prompted: true, box.ctx)
        #expect(progress()?["state"] == "stopped")

        // 완료한 진행 상황은 그 세션의 터미널로 돌아오면 지운다 (다른 앱이면 그대로)
        _ = call(["task": "끝", "done": true])
        #expect(!Pins.clearDoneProgress(frontmost: "com.other.app", box.ctx))
        #expect(progress()?["state"] == "done")
        #expect(Pins.clearDoneProgress(frontmost: Sandbox.terminal, box.ctx))
        #expect(progress() == .null)
        _ = call(["task": "진행 중"])
        #expect(!Pins.clearDoneProgress(frontmost: Sandbox.terminal, box.ctx))  // 완료가 아니면 지우지 않는다

        // 고정을 풀면 진행 상황도 지운다
        Pins.remove("claude", "s1", box.ctx)
        #expect(Sessions.read("claude", "s1", box.ctx)["progress"] == nil)
    }

    @Test func statuslineStoresLimits() {
        let box = Sandbox()
        let input = #"{"model": {"display_name": "Opus"}, "rate_limits": {"five_hour": {"used_percentage": 12.5}, "seven_day": {"used_percentage": 40.6}}}"#
        #expect(Statusline.run(Data(input.utf8), box.ctx) == "Opus · 5h 12% · 7d 41%")
        #expect(box.read("home/usage/claude.json")?["rate_limits"]?["five_hour"]?["used_percentage"] == 12.5)
        #expect(Statusline.run(Data("not json".utf8), box.ctx) == nil)
    }

    /// 오래 쉰 세션이 예전 값으로 덮어쓰지 않는다. 기간이 초기화되면 새 값을 쓴다
    @Test func statuslineKeepsLatestWindowValue() {
        let box = Sandbox()
        func run(_ five: Double, _ reset: Int) {
            let input = #"{"rate_limits": {"five_hour": {"used_percentage": \#(five), "resets_at": \#(reset)}}}"#
            _ = Statusline.run(Data(input.utf8), box.ctx)
        }
        func stored() -> JSON? { box.read("home/usage/claude.json")?["rate_limits"]?["five_hour"]?["used_percentage"] }
        run(60, 1000)
        run(40, 1000)   // 같은 기간의 오래된 값
        #expect(stored() == 60)
        run(70, 1000)
        #expect(stored() == 70)
        run(90, 500)    // 지난 기간의 값
        #expect(stored() == 70)
        run(5, 2000)    // 초기화됨
        #expect(stored() == 5)
    }

    /// 같은 기간이면 더 최근에 활동한 세션의 값: 초기화 쿠폰으로 사용량이 내려가도 반영하고, 쉬던 세션의 예전 값은 무시한다
    @Test func statuslineFollowsMostRecentlyActiveSession() throws {
        let box = Sandbox()
        let idle = box.base + "/idle.jsonl", active = box.base + "/active.jsonl"
        FileManager.default.createFile(atPath: idle, contents: Data())
        FileManager.default.createFile(atPath: active, contents: Data())
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: idle)
        func run(_ used: Double, _ transcript: String) {
            let input = #"{"transcript_path": "\#(transcript)", "rate_limits": {"seven_day": {"used_percentage": \#(used), "resets_at": 1000}}}"#
            _ = Statusline.run(Data(input.utf8), box.ctx)
        }
        func stored() -> JSON? { box.read("home/usage/claude.json")?["rate_limits"]?["seven_day"]?["used_percentage"] }
        run(79, idle)
        run(1, active)   // 쿠폰으로 초기화: 같은 기간인데 줄었다
        #expect(stored() == 1)
        run(79, idle)    // 쉬던 세션이 예전 값을 다시 보냄
        #expect(stored() == 1)
        run(2, active)
        #expect(stored() == 2)
    }
}
