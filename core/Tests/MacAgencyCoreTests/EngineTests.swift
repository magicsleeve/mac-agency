import Foundation
import Testing
@testable import MacAgencyCore

@Suite struct EngineTests {
    @Test func notificationAnswerIsReturnedAndLogged() {
        let box = Sandbox(output: "allow")
        let result = Engine.ask(request(), box.ctx)
        #expect(result == HookResult("allow", source: "notification"))
        #expect(box.log.last?["outcome"]?.string == "allow")
        #expect(box.banners.first?.buttons == "yesno")
        #expect(box.eventually { Pending.load(box.ctx).isEmpty })  // 끝나면 대기열에서 지운다
    }

    @Test func replyKeepsLineBreaks() {
        let box = Sandbox(output: "reply:첫 줄\\n둘째 줄")
        let result = Engine.ask(request("stop", actions: ["reply"]), box.ctx)
        #expect(result.outcome == "reply" && result.text == "첫 줄\n둘째 줄")
    }

    @Test func menuAnswerWinsAndClosesNotification() {
        let box = Sandbox(output: "allow", delay: "10")
        box.answerFromMenu("deny")
        let started = Date()
        let result = Engine.ask(request(), box.ctx)
        #expect(result == HookResult("deny", source: "menu"))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func menuDismissEndsWithoutDecision() {
        let box = Sandbox(output: "", delay: "10")
        box.answerFromMenu("dismiss")
        #expect(Engine.ask(request("stop", actions: ["reply"]), box.ctx).outcome == "dismissed")
    }

    @Test func skipsWhenTargetIsFocused() {
        let box = Sandbox(output: "allow", frontmost: Sandbox.terminal)
        let result = Engine.ask(request(), box.ctx)
        #expect(result == HookResult("skipped", source: "focus", reason: "target-focused"))
        #expect(box.banners.isEmpty)
    }

    @Test func deferQueuesWithoutBannerWhileFocused() {
        let box = Sandbox(output: "allow", frontmost: Sandbox.terminal)
        box.answerFromMenu("allow")
        let result = Engine.ask(request(focus: "defer", cancelOnFocus: false), box.ctx)
        #expect(result == HookResult("allow", source: "menu"))
        #expect(box.banners.isEmpty)  // 보고 있는 동안 알림은 띄우지 않았다
    }

    @Test func timeoutIsRecordedAsExpired() {
        let box = Sandbox(output: "", delay: "10")
        let result = Engine.ask(request(timeout: 0.5), box.ctx)
        #expect(result.outcome == "timeout")
        let expired = Sessions.expiredRequests("codex", box.ctx)
        #expect(expired.count == 1 && expired[0]["session"]?.string == "s1")
    }

    @Test func settingsDisableAgentAndBanner() {
        let box = Sandbox(output: "allow")
        _ = try? UserSettings.set("agents.codex.enabled", "false", box.ctx)
        #expect(Engine.ask(request(), box.ctx) == HookResult("skipped", source: "settings", reason: "disabled"))
        _ = try? UserSettings.set("agents.codex.enabled", "true", box.ctx)
        _ = try? UserSettings.set("permission.banner", "false", box.ctx)
        box.answerFromMenu("allow")
        #expect(Engine.ask(request(), box.ctx) == HookResult("allow", source: "menu"))
        #expect(box.banners.isEmpty)
    }

    /// 작업 완료 끄기: 처리하지 않는다. 답장 끄기: 알림만 띄우고 기다리지 않는다(답장 버튼 없음)
    @Test func settingsStopOffAndReplyOff() {
        let box = Sandbox(output: "")
        _ = try? UserSettings.set("stop.enabled", "false", box.ctx)
        #expect(Engine.ask(request("stop", actions: ["reply"]), box.ctx) == HookResult("skipped", source: "settings", reason: "stop-off"))
        #expect(box.banners.isEmpty)
        _ = try? UserSettings.set("stop.enabled", "true", box.ctx)
        _ = try? UserSettings.set("stop.reply", "false", box.ctx)
        #expect(Engine.ask(request("stop", actions: ["reply"]), box.ctx) == HookResult("skipped", source: "engine", reason: "notify-only"))
        var shown = request("stop", actions: ["reply"])
        #expect(UserSettings.apply(&shown, UserSettings.load(box.ctx)) == nil)
        #expect(!shown.wait && shown.actions.isEmpty)
        // + 버튼으로 연 세션의 첫 완료는 설정과 관계없이 기다린다
        var greeting = request("stop", actions: ["reply"])
        _ = try? UserSettings.set("stop.enabled", "false", box.ctx)
        #expect(UserSettings.apply(&greeting, UserSettings.load(box.ctx), greeting: true) == nil)
        #expect(greeting.wait && greeting.actions == ["reply"])
    }

    /// 에이전트 앱이 직접 알리는 요청: 배너 없이 대기열에만 올리고 메뉴 응답으로 끝난다. 설정을 켜면 배너를 띄운다
    @Test func appNotifiedPermissionSkipsBanner() throws {
        let box = Sandbox(output: "allow", delay: "10")
        var quiet = request(focus: "defer", cancelOnFocus: false)
        quiet.appNotifies = true
        box.answerFromMenu("allow")
        #expect(Engine.ask(quiet, box.ctx) == HookResult("allow", source: "menu"))
        #expect(box.banners.isEmpty)

        let loud = Sandbox(output: "deny")
        try UserSettings.set("permission.banner_in_agent_app", "true", loud.ctx)
        #expect(Engine.ask(quiet, loud.ctx) == HookResult("deny", source: "notification"))
        #expect(!loud.banners.isEmpty)
    }

    /// 대상 앱에서 키 입력(메뉴 막대 앱이 감지): 그 앱을 기다리는 요청만, 막 올라온 건 빼고 결정 없이 끝낸다
    @Test func typingInTargetAppEndsRequest() {
        let box = Sandbox()
        let finished = ResultBox()
        Thread.detachNewThread { finished.set(Engine.ask(request(), box.ctx)) }
        #expect(box.eventually { !Pending.load(box.ctx).isEmpty })
        #expect(Pending.typedIn(Sandbox.terminal, box.ctx).isEmpty)  // 막 올라온 요청은 건너뛴다
        #expect(Pending.typedIn("com.other.app", minAge: 0, box.ctx).isEmpty)  // 다른 앱
        #expect(Pending.typedIn(Sandbox.terminal, minAge: 0, box.ctx).count == 1)
        #expect(finished.wait(5) == HookResult("cancelled", source: "keyboard", reason: "typed-in-app"))
    }

    /// 메뉴 막대 앱이 꺼져 있으면 관여하지 않는다
    @Test func appOffLeavesAgentAlone() {
        let box = Sandbox(output: "allow", app: false)
        #expect(Engine.ask(request(), box.ctx) == HookResult("skipped", source: "engine", reason: "app-off"))
        #expect(box.log.last?["reason"] == "app-off")
    }

    /// 기다리는 중에 앱이 꺼지면 바로 결정 없이 끝난다 (시간 초과까지 기다리지 않는다)
    @Test func quittingAppEndsWaitingHook() {
        let box = Sandbox(output: "", delay: "10")
        Thread.detachNewThread {
            _ = box.eventually(5) { !Pending.load(box.ctx).isEmpty }
            box.quitApp()
        }
        let started = Date()
        #expect(Engine.ask(request(), box.ctx) == HookResult("cancelled", source: "app", reason: "app-gone"))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// 알림을 닫으면(✕) 결정 없이 끝난다
    @Test func dismissingNotificationEndsWithoutDecision() {
        let box = Sandbox(output: "dismissed")
        #expect(Engine.ask(request("stop", actions: ["reply"]), box.ctx) == HookResult("dismissed", source: "notification"))
    }

    @Test func notifyOnlyDoesNotWait() {
        let box = Sandbox(output: "allow", delay: "5")
        let started = Date()
        let result = Engine.ask(request(actions: [], wait: false), box.ctx)
        #expect(result == HookResult("skipped", source: "engine", reason: "notify-only"))
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(box.eventually { box.banners.first?.detached == true })
        #expect(Pending.load(box.ctx).isEmpty)  // 대기열에는 올리지 않는다
    }

    @Test func transcriptAnswerCancelsNotification() throws {
        let box = Sandbox(output: "", delay: "10")
        let transcript = box.base + "/t.jsonl"
        FileManager.default.createFile(atPath: transcript, contents: Data())
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.5)
            let lines = [
                #"{"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "ls"}}]}}"#,
                #"{"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}]}}"#,
            ]
            if let handle = FileHandle(forWritingAtPath: transcript) {
                handle.seekToEndOfFile()
                handle.write(Data((lines.joined(separator: "\n") + "\n").utf8))
                try? handle.close()
            }
        }
        var asked = request(cancelOnFocus: false)
        asked.watch = Watch(type: "claude-transcript", params: ["path": .string(transcript), "mode": "tool", "tool": "Bash",
                                                                 "input": ["command": "ls"]])
        #expect(Engine.ask(asked, box.ctx) == HookResult("cancelled", source: "watch", reason: "resolved-elsewhere"))
    }

    @Test func hookRunnerWritesAgentOutput() {
        let box = Sandbox(output: "reply:다음 작업")
        let payload = #"{"session_id": "c1", "cwd": "/w/x", "last_assistant_message": "끝"}"#
        let output = HookRunner.run(hook: "codex/v0_172", event: "Stop", input: Data(payload.utf8), box.ctx)
        #expect(output.flatMap { try? JSON.parse($0) } == ["decision": "block", "reason": "다음 작업"])
        // 잘못된 입력·모르는 변환기는 결정 없이 끝내고 기록만 남긴다 (fail-open)
        #expect(HookRunner.run(hook: "codex/v9_9", event: "Stop", input: Data("{}".utf8), box.ctx) == nil)
        #expect(HookRunner.run(hook: "codex/v0_172", event: "Stop", input: Data("not json".utf8), box.ctx) == nil)
        #expect(box.log.suffix(2).map { $0["reason"]?.string } == ["hook-missing", "invalid-json"])
    }
}

/// 터미널에 있어서 에이전트 자체 프롬프트로 넘긴 요청은 메뉴에 "터미널에서 답하세요" 카드로 남는다
/// Codex 앱(ChatGPT.app) 안의 codex: 환경 변수에 앱 정보가 없어 조상 중 가장 바깥 .app을 대상 앱으로 본다
@Test func desktopAppAgentTargetsOutermostApp() throws {
    let box = Sandbox()
    func bundle(_ path: String, _ id: String) throws {
        let contents = box.base + "/" + path + "/Contents"
        try FileManager.default.createDirectory(atPath: contents + "/MacOS", withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "main"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: contents + "/Info.plist"))
    }
    try bundle("Outer.app", "com.test.outer")
    try bundle("Outer.app/Contents/Helpers/Helper.app", "com.test.outer.helper")
    try bundle("Outer.app/Contents/Resources/cli/CLI.app", "com.test.outer.cli")
    let agent = box.base + "/Outer.app/Contents/Resources/cli/CLI.app/Contents/MacOS/agent"
    let helper = box.base + "/Outer.app/Contents/Helpers/Helper.app/Contents/MacOS/Helper"
    let outer = box.base + "/Outer.app/Contents/MacOS/Outer"
    #expect(Processes.outermostAppBundle(["/bin/zsh", agent, helper, outer]) == "com.test.outer")
    #expect(Processes.outermostAppBundle(["/bin/zsh", agent]) == "com.test.outer")  // 경로상 가장 바깥 .app
    #expect(Processes.outermostAppBundle(["/bin/zsh", "/usr/bin/login"]) == nil)
}

/// Herdr는 libghostty라 TERM_PROGRAM=ghostty지만 맨 앞 앱은 Herdr.app이다
@Test func herdrTargetsHerdrApp() {
    let env = ["TERM_PROGRAM": "ghostty", "HC_TERMINAL_SOCKET": "/Users/u/.local/state/herdr-core/default/default.sock",
               "MACAGENCY_FRONTMOST": ""]
    #expect(Processes.guessTargetBundle(Context(environment: env)) == "dev.herdr.app")
    #expect(Processes.guessTargetBundle(Context(environment: ["TERM_PROGRAM": "ghostty", "MACAGENCY_FRONTMOST": ""])) == "com.mitchellh.ghostty")
}

@Test func handoffIsShownUntilSessionMovesOn() {
    let box = Sandbox(frontmost: Sandbox.terminal)
    var asked = request(agent: "claude")
    asked.handoff = true
    asked.cancelOnFocus = true
    let result = Engine.ask(asked, box.ctx)
    #expect(result.reason == "target-focused")
    let expired = Sessions.expiredRequests("claude", box.ctx)
    #expect(expired.count == 1)
    #expect(expired.first?["reason"] == "handoff")
    // 승인돼 도구가 실행되면(PostToolUse) 세션이 넘어가 카드가 사라진다
    Sessions.setStatus("claude", "s1", "working", process: nil, box.ctx)
    #expect(Sessions.expiredRequests("claude", box.ctx).isEmpty)
    // handoff가 아닌 요청은 터미널에 있어서 넘겨도 남기지 않는다
    var plain = request(agent: "claude")
    plain.session = "s2"
    _ = Engine.ask(plain, box.ctx)
    #expect(Sessions.expiredRequests("claude", box.ctx).isEmpty)
}

/// + 버튼의 최근 폴더: 세션을 시작한 작업 공간만. 요청의 cwd(하위 폴더)는 넣지 않는다
@Test func recentFoldersKeepSessionRoots() throws {
    let box = Sandbox(frontmost: Sandbox.terminal)
    let root = box.base + "/proj", sub = root + "/build/out"
    try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: true)
    let start: JSON = ["session_id": "s1", "cwd": .string(root), "hook_event_name": "SessionStart"]
    _ = HookRunner.run(hook: "claude/v2_1", event: "SessionStart", input: Data(start.dumps().utf8), box.ctx)
    var asked = request(agent: "claude")
    asked.cwd = sub
    _ = Engine.ask(asked, box.ctx)
    #expect(Launch.recentFolders(box.ctx) == [root])
    // 예전에 쌓인 하위 폴더는 목록에서 뺀다
    box.write("home/recent_folders.json", ["schema": 1, "folders": [.string(sub), .string(root)]])
    #expect(Launch.recentFolders(box.ctx) == [root])
}

/// 프롬프트를 보낼 때 맨 앞이던 앱을 그 세션의 터미널로 기억하고, 환경 변수로 추정한 값보다 먼저 쓴다
@Test func promptSubmitRemembersFrontmostAsTarget() {
    let box = Sandbox(output: "allow", delay: "10", frontmost: "dev.herdr.app")  // 환경 변수 추정은 com.test.terminal
    let prompt: JSON = ["session_id": "s1", "cwd": "/tmp/demo", "prompt": "hi"]
    _ = HookRunner.run(hook: "codex/v0_172", event: "UserPromptSubmit", input: Data(prompt.dumps().utf8), box.ctx)
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "dev.herdr.app")

    // 다른 상태 기록·요청 기록이 덮어써도 남는다
    _ = HookRunner.run(hook: "codex/v0_172", event: "PostToolUse", input: Data(prompt.dumps().utf8), box.ctx)
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "dev.herdr.app")

    // 그 앱을 보고 있으면 알림 없이 넘긴다
    let result = Engine.ask(request(), box.ctx)
    #expect(result == HookResult("skipped", source: "focus", reason: "target-focused"))
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "dev.herdr.app")

    // 자동 압축으로 다시 시작하거나 맨 앞이 이 앱 자신이면 기억을 바꾸지 않는다
    box.ctx.environment["MACAGENCY_FRONTMOST"] = "com.other.app"
    let compact: JSON = ["session_id": "s1", "cwd": "/tmp/demo", "source": "compact"]
    _ = HookRunner.run(hook: "claude/v2_1", event: "SessionStart", input: Data(compact.dumps().utf8), box.ctx)
    box.ctx.environment["MACAGENCY_FRONTMOST"] = "com.emuggie.macagency.menubar"
    _ = HookRunner.run(hook: "codex/v0_172", event: "UserPromptSubmit", input: Data(prompt.dumps().utf8), box.ctx)
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "dev.herdr.app")
    #expect(Sessions.observedTarget("claude", "s1", box.ctx) == nil)
}

/// 로그가 커지면 hook.log.1로 넘기고 새로 쓴다 (최대 두 파일)
@Test func logRotatesWhenLarge() {
    let box = Sandbox()
    let path = box.base + "/hook.log"
    FileManager.default.createFile(atPath: path, contents: Data(repeating: 0x20, count: Int(Logs.rotateBytes)))
    Logs.write(["outcome": "first"], box.ctx)
    #expect(FileManager.default.fileExists(atPath: path + ".1"))
    #expect(!FileManager.default.fileExists(atPath: path))
    Logs.write(["outcome": "second"], box.ctx)
    #expect(box.log.map { $0["outcome"] } == ["second"])
}

/// 로그에 대상 앱·기다린 시간·맨 앞 앱이 바뀐 기록을 남긴다 (간헐적인 "돌아와도 안 거둬짐" 추적용)
@Test func logRecordsTargetAndFrontmostChanges() {
    let box = Sandbox(output: "", delay: "10", frontmost: "com.other.app")
    box.answerFromMenu("dismiss")
    _ = Engine.ask(request("stop", actions: ["reply"]), box.ctx)
    let record = box.log.last
    #expect(record?["outcome"] == "dismissed")
    #expect(record?["target"] == .string(Sandbox.terminal))
    #expect(record?["waited"]?.double != nil)
    #expect(record?["front"]?.array?.first?.array?.last == "com.other.app")

    let focused = Sandbox(output: "", frontmost: Sandbox.terminal)
    _ = Engine.ask(request("stop", actions: ["reply"]), focused.ctx)
    #expect(focused.log.last?["reason"] == "target-focused")
    #expect(focused.log.last?["front"]?.array?.first?.array?.last == .string(Sandbox.terminal))
}

/// 대기 메시지·원격 프롬프트처럼 다른 앱이 맨 앞일 때 제출된 프롬프트 한 번으로는 터미널을 바꾸지 않는다
@Test func oneOffFrontmostDoesNotReplaceTerminal() {
    let box = Sandbox(frontmost: "dev.herdr.app")  // 환경 변수 추정은 com.test.terminal
    let prompt: JSON = ["session_id": "s1", "cwd": "/tmp/demo", "prompt": "hi"]
    func submit(_ front: String) {
        box.ctx.environment["MACAGENCY_FRONTMOST"] = front
        _ = HookRunner.run(hook: "codex/v0_172", event: "UserPromptSubmit", input: Data(prompt.dumps().utf8), box.ctx)
    }
    submit("dev.herdr.app")
    submit("com.google.Chrome")  // 한 번: 후보로만
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "dev.herdr.app")
    submit("dev.herdr.app")  // 원래 앱을 다시 보면 후보를 버린다
    submit("com.google.Chrome")
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "dev.herdr.app")
    submit("com.google.Chrome")  // 두 번 연달아: 바꾼다
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == "com.google.Chrome")
    submit(Sandbox.terminal)  // 환경 변수 추정과 같으면 한 번에 바꾼다
    #expect(Sessions.observedTarget("codex", "s1", box.ctx) == Sandbox.terminal)
}

/// 맨 앞 앱은 메뉴 막대 앱이 연결로 알려 준다(lsappinfo를 띄우지 않는다): 처음 값으로 포커스를 판단하고, 바뀌면 기다리던 요청이 거둬진다
@Test func frontmostComesFromApp() throws {
    let box = Sandbox(output: "", delay: "10")
    box.ctx.environment["MACAGENCY_FRONTMOST"] = nil
    _ = try UserSettings.set("focus.return_delay_seconds", "0.2", box.ctx)
    var asked = request("stop", actions: ["reply"])
    asked.targetBundle = Sandbox.terminal

    box.hub?.setFrontmost(Sandbox.terminal)
    #expect(Engine.ask(asked, box.ctx) == HookResult("skipped", source: "focus", reason: "target-focused"))

    box.hub?.setFrontmost("com.other.app")
    let result = ResultBox()
    let ctx = box.ctx
    Thread.detachNewThread { result.set(Engine.ask(asked, ctx)) }
    #expect(box.eventually { !box.banners.isEmpty })
    box.hub?.setFrontmost(Sandbox.terminal)
    #expect(result.wait(5) == HookResult("cancelled", source: "focus", reason: "returned-to-app"))
    #expect(box.log.last?["front"]?.array?.compactMap { $0.array?.last?.string } == ["com.other.app", Sandbox.terminal])
}
