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
