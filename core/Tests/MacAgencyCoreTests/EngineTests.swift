import Foundation
import Testing
@testable import MacAgencyCore

@Suite struct EngineTests {
    @Test func notificationAnswerIsReturnedAndLogged() {
        let box = Sandbox(output: "allow")
        let result = Engine.ask(request(), box.ctx)
        #expect(result == HookResult("allow", source: "notification"))
        #expect(box.log.last?["outcome"]?.string == "allow")
        #expect(box.notifierArgs.contains("--buttons") && box.notifierArgs.contains("yesno"))
        #expect(Pending.load(box.ctx).isEmpty)  // 끝나면 대기열에서 지운다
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
        #expect(box.notifierArgs.isEmpty)
    }

    @Test func deferQueuesWithoutBannerWhileFocused() {
        let box = Sandbox(output: "allow", frontmost: Sandbox.terminal)
        box.answerFromMenu("allow")
        let result = Engine.ask(request(focus: "defer", cancelOnFocus: false), box.ctx)
        #expect(result == HookResult("allow", source: "menu"))
        #expect(box.notifierArgs.isEmpty)  // 보고 있는 동안 알림은 띄우지 않았다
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
        #expect(box.notifierArgs.isEmpty)
    }

    @Test func notifyOnlyDoesNotWait() {
        let box = Sandbox(output: "allow", delay: "5")
        let started = Date()
        let result = Engine.ask(request(actions: [], wait: false), box.ctx)
        #expect(result == HookResult("skipped", source: "engine", reason: "notify-only"))
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func transcriptAnswerCancelsNotification() throws {
        let box = Sandbox(output: "", delay: "10")
        let transcript = box.base + "/t.jsonl"
        FileManager.default.createFile(atPath: transcript, contents: Data())
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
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
