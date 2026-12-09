import Foundation
@testable import MacAgencyCore

/// 임시 상태 폴더와 가짜 알림 앱. 가짜 앱은 FAKE_NOTIFIER_DELAY초 뒤 FAKE_NOTIFIER_OUTPUT을 출력한다
final class Sandbox {
    let base: String
    var ctx: Context

    static let fakeNotifier = """
        #!/bin/sh
        [ -n "$FAKE_NOTIFIER_ARGS" ] && printf '%s\\n' "$@" > "$FAKE_NOTIFIER_ARGS"
        trap 'exit 0' TERM
        sleep "${FAKE_NOTIFIER_DELAY:-0}" &
        wait $!
        printf '%s\\n' "$FAKE_NOTIFIER_OUTPUT"
        """

    init(output: String = "", delay: String = "0", frontmost: String = "", _ extra: [String: String] = [:]) {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("macagency-" + UUID().uuidString).path
        try? FileManager.default.createDirectory(atPath: base + "/home", withIntermediateDirectories: true)
        let notifier = base + "/fake-notifier"
        try? Sandbox.fakeNotifier.write(toFile: notifier, atomically: true, encoding: .utf8)
        chmod(notifier, 0o755)
        var environment = ProcessInfo.processInfo.environment
        environment.merge([
            "HOME": base + "/user",
            "MACAGENCY_HOME": base + "/home",
            "MACAGENCY_STATE_DIR": base + "/pending",
            "MACAGENCY_LOG_FILE": base + "/hook.log",
            "MACAGENCY_NOTIFIER": notifier,
            "MACAGENCY_FRONTMOST": frontmost,
            "MACAGENCY_LANG": "ko",
            "MACAGENCY_OFFLINE": "1",
            "FAKE_NOTIFIER_OUTPUT": output,
            "FAKE_NOTIFIER_DELAY": delay,
            "FAKE_NOTIFIER_ARGS": base + "/notifier-args",
            "__CFBundleIdentifier": Sandbox.terminal,
            "PATH": "/usr/bin:/bin",
        ]) { _, new in new }
        environment.merge(extra) { _, new in new }
        ctx = Context(environment: environment, home: base + "/user", executable: "/nonexistent/macagency")
    }

    static let terminal = "com.test.terminal"

    deinit { try? FileManager.default.removeItem(atPath: base) }

    func write(_ relative: String, _ value: JSON) {
        let path = base + "/" + relative
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? (value.dumps() + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    func read(_ relative: String) -> JSON? { Files.readJSON(base + "/" + relative) }

    var log: [JSONObject] {
        ((try? String(contentsOfFile: base + "/hook.log", encoding: .utf8)) ?? "").pyLines.compactMap { (try? JSON.parse($0))?.object }
    }

    var notifierArgs: [String] {
        ((try? String(contentsOfFile: base + "/notifier-args", encoding: .utf8)) ?? "").pyLines
    }

    /// 대기열에 요청이 올라오면 메뉴처럼 응답한다
    func answerFromMenu(_ action: String, text: String = "", after delay: Double = 0.2) {
        let ctx = self.ctx
        DispatchQueue.global().async {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let id = Pending.load(ctx).first?["id"]?.string {
                    Thread.sleep(forTimeInterval: delay)
                    try? Pending.writeResponse(id, action, text: text, ctx)
                    return
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    /// 실행 파일을 만든다 (가짜 에이전트 등)
    func executable(_ relative: String, _ script: String) -> String {
        let path = base + "/" + relative
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? ("#!/bin/sh\n" + script + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
        return path
    }
}

func request(_ kind: String = "permission", agent: String = "codex", actions: [String] = ["allow", "deny"],
             focus: String = "skip", cancelOnFocus: Bool = true, wait: Bool = true, timeout: Double = 20) -> Request {
    var request = Request(kind: kind, agent: agent, title: "Codex · demo", body: "$ ls")
    request.cwd = "/tmp/demo"
    request.session = "s1"
    request.actions = actions
    request.focus = focus
    request.cancelOnFocus = cancelOnFocus
    request.wait = wait
    request.timeout = timeout
    return request
}
