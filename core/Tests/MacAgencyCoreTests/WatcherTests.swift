import Foundation
import Testing
@testable import MacAgencyCore

/// 터미널에서 승인해 명령이 실행되기 시작하면 (transcript에 아직 결과가 없어도) 알아챈다
@Test func commandStartedUnderAgentCountsAsAnswered() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let transcript = directory.appendingPathComponent("t.jsonl").path
    FileManager.default.createFile(atPath: transcript, contents: Data())
    let command = "sleep 3 # it's macagency-swift-test"
    var watcher = ClaudeTranscript(["path": .string(transcript), "mode": "tool", "tool": "Bash",
                                    "input": ["command": .string(command)], "agent_pid": .int(Int(getpid()))])
    #expect(watcher.poll() == nil)
    // Claude Code와 같은 모양: zsh -c '... && eval '<명령>' < /dev/null && pwd -P'
    let quoted = command.replacingOccurrences(of: "'", with: "'\"'\"'")
    let shell = try #require(Child.spawn("/bin/sh", ["-c", "true && eval '\(quoted)' < /dev/null && pwd -P"], captureOutput: false))
    defer { shell.forceKill(); _ = shell.isRunning }
    var reason: String?
    let deadline = Date().addingTimeInterval(3)
    while reason == nil && Date() < deadline {
        reason = watcher.poll()
        Thread.sleep(forTimeInterval: 0.2)
    }
    #expect(reason == "resolved-elsewhere")
}

@Test func spawnKeepsKoreanArgumentsComposed() throws {
    // Foundation Process는 인자를 NFD로 바꾼다. 알림 문구는 그대로 넘어가야 한다
    let child = try #require(Child.spawn("/bin/echo", ["작업 완료"], captureOutput: true))
    let output = String(decoding: child.readOutput(), as: UTF8.self)
    #expect(output == "작업 완료\n")
    #expect(Array(output.utf8) == Array("작업 완료\n".utf8))
}

/// REPL 안의 짧은 명령: 실행 감시가 보기 전에 끝나고 transcript에도 아직 없다. PostToolUse 표시로 알아챈다
@Test func toolFinishedInTerminalCountsAsAnswered() throws {
    let sandbox = Sandbox(frontmost: Sandbox.terminal)
    let ctx = sandbox.ctx
    let transcript = sandbox.base + "/t.jsonl"
    FileManager.default.createFile(atPath: transcript, contents: Data())
    let input: JSON = ["command": "ls", "description": "목록"]
    let permission: JSON = ["session_id": "s1", "transcript_path": .string(transcript), "cwd": "/tmp/demo",
                            "tool_name": "Bash", "tool_input": input]
    // 이전에 같은 명령이 끝난 표시는 새 요청을 끝내지 않는다
    try Files.atomicWrite(ToolDone.directory(ctx) + "/" + ToolDone.key("s1", "Bash", input), String(Files.now - 5))
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        _ = HookRunner.run(hook: "claude/v2_1", event: "PermissionRequest", input: Data(permission.dumps().utf8), ctx)
        finished.signal()
    }
    let deadline = Date().addingTimeInterval(5)
    while Pending.load(ctx).isEmpty && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    #expect(Pending.load(ctx).count == 1)
    #expect(finished.wait(timeout: .now() + 1) == .timedOut)
    // 다른 세션의 같은 명령은 상관없다
    var other = permission.object!
    other["session_id"] = "s2"
    _ = HookRunner.run(hook: "claude/v2_1", event: "PostToolUse", input: Data(JSON.object(other).dumps().utf8), ctx)
    #expect(finished.wait(timeout: .now() + 1) == .timedOut)
    _ = HookRunner.run(hook: "claude/v2_1", event: "PostToolUse", input: Data(permission.dumps().utf8), ctx)
    #expect(finished.wait(timeout: .now() + 3) == .success)
    #expect(sandbox.log.last?["reason"] == "resolved-elsewhere")
    #expect(sandbox.eventually { Pending.load(ctx).isEmpty })  // 허브는 연결이 닫힌 뒤 다른 스레드에서 거둔다
}

/// 대기 중인 요청이 없으면 PostToolUse는 표시를 남기지 않는다 (도구 호출마다 파일이 쌓이지 않게)
@Test func toolDoneMarksOnlyWhilePending() {
    let sandbox = Sandbox()
    ToolDone.mark("s1", "Bash", ["command": "ls"], sandbox.ctx)
    #expect(listDirectory(ToolDone.directory(sandbox.ctx)).isEmpty)
}
