import Foundation
@testable import MacAgencyCore

/// 가짜 알림: 띄운 알림을 기록하고, delay초 뒤 output("allow", "reply:텍스트(줄바꿈은 \\n)", "dismissed" 등)으로 답한다
final class FakePresenter: BannerPresenter {
    let output: String
    let delay: Double
    private let lock = NSLock()
    private var shownBanners: [Banner] = []

    init(output: String, delay: Double) {
        self.output = output
        self.delay = delay
    }

    var banners: [Banner] {
        lock.lock()
        defer { lock.unlock() }
        return shownBanners
    }

    func show(_ banner: Banner, _ hub: Hub) {
        lock.lock()
        shownBanners.append(banner)
        lock.unlock()
        guard !banner.detached, !output.isEmpty else { return }
        let output = self.output
        let delay = self.delay
        // GCD 스레드를 붙잡지 않게 전용 스레드에서 기다린다 (병렬 테스트에서 GCD가 굶으면 다른 테스트가 늦어진다)
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: delay)
            if output.hasPrefix("reply:") {
                hub.answered(banner: banner.id, "reply", text: String(output.dropFirst(6)).replacingOccurrences(of: "\\n", with: "\n"))
            } else {
                hub.answered(banner: banner.id, output)
            }
        }
    }

    func remove(_ id: String) {}
}

/// 임시 상태 폴더와 메뉴 막대 앱 대신 같은 프로세스에서 도는 허브(app: false면 앱이 꺼진 상태)
final class Sandbox {
    let base: String
    var ctx: Context
    let presenter: FakePresenter
    private(set) var hub: Hub?

    init(output: String = "", delay: String = "0", frontmost: String = "", app: Bool = true, _ extra: [String: String] = [:]) {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("macagency-" + UUID().uuidString).path
        try? FileManager.default.createDirectory(atPath: base + "/home", withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment.merge([
            "HOME": base + "/user",
            "MACAGENCY_HOME": base + "/home",
            // 유닉스 소켓 경로는 104바이트 제한이 있어 짧은 경로를 쓴다
            "MACAGENCY_SOCKET": "/tmp/mah-" + UUID().uuidString.prefix(12) + ".sock",
            "MACAGENCY_LOG_FILE": base + "/hook.log",
            "MACAGENCY_FRONTMOST": frontmost,
            "MACAGENCY_LANG": "ko",
            "MACAGENCY_OFFLINE": "1",
            "__CFBundleIdentifier": Sandbox.terminal,
            "PATH": "/usr/bin:/bin",
        ]) { _, new in new }
        environment.merge(extra) { _, new in new }
        ctx = Context(environment: environment, home: base + "/user", executable: "/nonexistent/macagency")
        presenter = FakePresenter(output: output, delay: Double(delay) ?? 0)
        if app { hub = Hub.start(ctx, presenter: presenter) }
    }

    static let terminal = "com.test.terminal"

    deinit {
        hub?.stop()
        try? FileManager.default.removeItem(atPath: base)
    }

    /// 메뉴 막대 앱을 끈다
    func quitApp() {
        hub?.stop()
        hub = nil
    }

    func write(_ relative: String, _ value: JSON) {
        let path = base + "/" + relative
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? (value.dumps() + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    func read(_ relative: String) -> JSON? { Files.readJSON(base + "/" + relative) }

    var log: [JSONObject] {
        ((try? String(contentsOfFile: base + "/hook.log", encoding: .utf8)) ?? "").pyLines.compactMap { (try? JSON.parse($0))?.object }
    }

    var banners: [Banner] { presenter.banners }

    /// 대기열에 요청이 올라오면 메뉴처럼 응답한다
    func answerFromMenu(_ action: String, text: String = "", after delay: Double = 0.2) {
        let ctx = self.ctx
        Thread.detachNewThread {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if let id = Pending.load(ctx).first?["id"]?.string {
                    Thread.sleep(forTimeInterval: delay)
                    try? Hub.local(ctx)?.respond(id, action, text: text)
                    return
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    /// 훅처럼 요청을 하나 올리고 연결을 돌려준다 (닫으면 대기열에서 빠진다)
    func submit(_ entry: JSON) -> HubConnection? {
        guard let link = HubClient.connect(ctx), link.send(["type": "request", "entry": entry]),
              case .message(let ack) = link.receive(timeout: 3), ack["type"]?.string == "ok" else { return nil }
        return link
    }

    /// 조건이 맞을 때까지 기다린다 (허브는 다른 스레드에서 처리한다)
    func eventually(_ timeout: Double = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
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

/// 다른 스레드의 결과를 받는다
final class ResultBox {
    private let semaphore = DispatchSemaphore(value: 0)
    private var value: HookResult?

    func set(_ result: HookResult) {
        value = result
        semaphore.signal()
    }

    func wait(_ timeout: Double) -> HookResult? {
        semaphore.wait(timeout: .now() + timeout) == .success ? value : nil
    }
}
