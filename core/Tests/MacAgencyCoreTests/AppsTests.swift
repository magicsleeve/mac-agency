import Foundation
import Testing
@testable import MacAgencyCore

private let claude = "/Users/u/.local/share/claude/versions/2.1.354"
private let herdr = "/Users/u/.local/share/herdr-core/active/Herdr Core.app/Contents/MacOS/herdr-core"

private func origin(_ paths: [String], _ arguments: [String] = []) -> AppOrigin {
    AppOrigin.resolve(paths) { _ in arguments }
}

/// 셸과 에이전트를 건너뛴 가장 가까운 조상이 출처다
@Test func originIsNearestAppThatRanTheAgent() throws {
    // 터미널에서 띄운 앱이 다시 띄운 에이전트: 터미널이 아니라 그 앱
    let nested = origin(["/bin/sh", claude, "/Users/u/work/release/mymen-ui", "/bin/zsh", herdr])
    #expect(nested.id == "/Users/u/work/release/mymen-ui")
    #expect(nested.name == "mymen-ui")
    #expect(!nested.inheritsTerminal)
    #expect(origin(["/bin/sh", claude, "/bin/zsh", herdr]).id == "dev.herdr.app")
    #expect(origin(["/bin/sh", claude, "/bin/zsh", claude, "/bin/zsh", herdr]).name == "Herdr")  // 에이전트가 띄운 에이전트
    #expect(origin(["/bin/sh", claude, "/bin/zsh", "/opt/homebrew/bin/tmux"]).inheritsTerminal)
    #expect(origin(["/bin/sh", "/usr/local/bin/codex"]) == AppOrigin.unknown)  // 데몬으로 떨어진 에이전트

    // 번들: 경로상 가장 바깥 .app의 id와 이름
    let box = Sandbox(app: false)
    let app = box.base + "/Outer.app"
    try FileManager.default.createDirectory(atPath: app + "/Contents", withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": "com.test.outer", "CFBundleName": "Outer Name", "CFBundlePackageType": "APPL"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
    let bundled = origin([app + "/Contents/Resources/CLI.app/Contents/MacOS/codex", app + "/Contents/Helpers/H.app/Contents/MacOS/H"])
    #expect(bundled.id == "com.test.outer")
    #expect(bundled.name == "Outer Name")
}

@Test func originOfScripts() {
    let node = "/opt/homebrew/bin/node"
    #expect(origin([node], ["node", "--inspect", "/w/worker.js"]).name == "node · worker.js")
    #expect(origin([node], ["node", "/w/worker.js"]).id == "/w/worker.js")
    #expect(origin([node], ["node", "/opt/lib/node_modules/@openai/codex/bin/codex.js"]) == AppOrigin.unknown)
    // 한 줄 코드는 이름으로 남기지 않는다
    let python = "/opt/homebrew/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
    #expect(origin([python], ["python3", "-c", "print('secret')"]).name == "Python")
}

/// 처음 본 앱은 목록에 저절로 생기고, 승인 요청과 작업 완료를 따로 고른다
@Test func appModesApplyPerKind() throws {
    let box = Sandbox(output: "allow", ["MACAGENCY_ORIGIN": "/w/mymen-ui"])
    #expect(Apps.state(box.ctx).array?.isEmpty == true)
    #expect(Engine.ask(request(), box.ctx).outcome == "allow")
    let row = Apps.state(box.ctx).array?.first
    #expect(row?["name"]?.string == "mymen-ui")
    #expect(row?["permission"]?.string == "default" && row?["stop"]?.string == "default")
    #expect(box.log.last?["app"]?.string == "/w/mymen-ui")
    #expect(box.banners.count == 1)

    try Apps.set("/w/mymen-ui", "permission", "ignore", box.ctx)
    #expect(Engine.ask(request(), box.ctx) == HookResult("skipped", source: "settings", reason: "app-ignored"))
    #expect(box.banners.count == 1)
    _ = Engine.ask(request("stop", actions: ["reply"], timeout: 1), box.ctx)  // 작업 완료는 그대로 알린다
    #expect(box.banners.count == 2)

    // 다른 앱에는 영향이 없다
    box.ctx.environment["MACAGENCY_ORIGIN"] = "/w/other"
    #expect(Engine.ask(request(), box.ctx).outcome == "allow")
}

@Test func menuOnlyModeQueuesWithoutBanner() throws {
    let box = Sandbox(["MACAGENCY_ORIGIN": "/w/mymen-ui"])
    Apps.note(try #require(AppOrigin.current(box.ctx)), box.ctx)
    try Apps.set("/w/mymen-ui", "permission", "menu", box.ctx)
    box.answerFromMenu("allow")
    #expect(Engine.ask(request(), box.ctx).source == "menu")
    #expect(box.banners.isEmpty)
}

@Test func appListValidatesAndForgets() throws {
    let box = Sandbox(app: false, ["MACAGENCY_ORIGIN": "/w/mymen-ui"])
    #expect(throws: CommandError.self) { try Apps.set("/w/mymen-ui", "permission", "ignore", box.ctx) }  // 아직 본 적 없음
    let start: JSON = ["session_id": "s1", "cwd": "/tmp/demo", "source": "startup"]
    _ = HookRunner.run(hook: "claude/v2_1", event: "SessionStart", input: Data(start.dumps().utf8), box.ctx)
    #expect(throws: CommandError.self) { try Apps.set("/w/mymen-ui", "permission", "loud", box.ctx) }
    #expect(throws: CommandError.self) { try Apps.set("/w/mymen-ui", "other", "ignore", box.ctx) }
    try Apps.set("/w/mymen-ui", "stop", "ignore", box.ctx)
    #expect(Apps.mode("/w/mymen-ui", "stop", box.ctx) == "ignore")
    #expect(Apps.mode("/w/mymen-ui", "permission", box.ctx) == "notify")
    #expect(try Apps.forget("/w/mymen-ui", box.ctx))
    #expect(Apps.mode("/w/mymen-ui", "stop", box.ctx) == "notify")
}

/// 번들 id가 없는 앱이 맨 앞이면 lsappinfo가 "[ NULL ]"을 준다. 저장된 값도 모르는 것으로 본다
@Test func nullBundleIsUnknownTarget() {
    #expect(Processes.validBundle("[ NULL ]") == nil)
    #expect(Processes.validBundle("dev.herdr.app") == "dev.herdr.app")
    let adopted = Sessions.adoptTarget(["target_bundle": "[ NULL ]"], observed: "dev.herdr.app", guess: { nil })
    #expect(adopted.bundle == "dev.herdr.app")
    #expect(Sessions.adoptTarget(["target_bundle": "[ NULL ]"], observed: nil, guess: { nil }).bundle == .null)
}

/// 번들 없는 앱이 띄운 세션은 물려받은 터미널 환경 변수를 대상 앱으로 쓰지 않는다
@Test func bundlelessOriginDoesNotTargetInheritedTerminal() {
    let box = Sandbox(output: "allow", frontmost: Sandbox.terminal, ["MACAGENCY_ORIGIN": "/w/mymen-ui"])
    #expect(Engine.ask(request(), box.ctx).outcome == "allow")
    box.ctx.environment["MACAGENCY_ORIGIN"] = nil
    #expect(Engine.ask(request(), box.ctx).reason == "target-focused")
}

/// 앱에서 고르지 않았으면 기본값을 따르고, 고른 값(알림 포함)이 기본값보다 먼저다
@Test func appsFollowDefaultsUnlessChosen() throws {
    let box = Sandbox(output: "allow", ["MACAGENCY_ORIGIN": "/w/a"])
    #expect(Apps.defaults(box.ctx) == ["permission": "notify", "stop": "notify", "message": "notify"])
    try Apps.set(Apps.inherit, "permission", "ignore", box.ctx)
    // 처음 보는 앱도 기본값을 따른다. 목록에 추가돼도 기본값은 남는다
    #expect(Engine.ask(request(), box.ctx).reason == "app-ignored")
    #expect(Apps.defaults(box.ctx) == ["permission": "ignore", "stop": "notify", "message": "notify"])
    #expect(Apps.mode("/w/a", "stop", box.ctx) == "notify")

    try Apps.set("/w/a", "permission", "notify", box.ctx)
    #expect(Engine.ask(request(), box.ctx).outcome == "allow")
    try Apps.set("/w/a", "permission", Apps.inherit, box.ctx)
    #expect(Apps.mode("/w/a", "permission", box.ctx) == "ignore")
    #expect(throws: CommandError.self) { try Apps.set(Apps.inherit, "permission", Apps.inherit, box.ctx) }
}

private func send(_ box: Sandbox, from: String = "deploy-script", title: String = "배포 완료", _ extra: JSONObject = [:]) -> JSONObject? {
    var message: JSONObject = ["type": "message", "title": .string(title), "message": "3분 12초", "from": .string(from)]
    message.merge(extra)
    return HubClient.ask(message, box.ctx)
}

/// 다른 프로그램이 보낸 메시지: 배너만 띄우고, 보낸 쪽이 앱 목록에 생긴다. 로그에 내용은 남기지 않는다
@Test func externalMessageShowsBanner() throws {
    let box = Sandbox()
    #expect(send(box)?["shown"]?.bool == true)
    let banner = try #require(box.banners.first)
    #expect(banner.title == "배포 완료" && banner.body == "3분 12초" && banner.subtitle == "deploy-script")
    #expect(banner.detached && banner.buttons == "none" && banner.activate == nil)
    #expect(Apps.state(box.ctx).array?.first?["id"]?.string == "deploy-script")
    #expect(box.log.last?["app"]?.string == "deploy-script")
    #expect(box.log.last.map { !JSON.object($0).dumps().contains("3분") } == true)

    // 빠진 필드와 예약된 이름은 거절한다
    #expect(send(box, title: " ")?["reason"]?.string == "invalid-message")
    #expect(send(box, from: Apps.inherit)?["reason"]?.string == "invalid-from")
    #expect(box.banners.count == 1)
}

@Test func externalMessageActivatesInstalledApp() {
    let box = Sandbox()
    #expect(send(box, from: "com.apple.finder")?["type"]?.string == "ok")  // from이 앱이면 그 앱
    #expect(send(box, ["activate": "com.apple.finder"])?["warning"] == nil)
    #expect(send(box, ["activate": "com.test.not-installed"])?["warning"] != nil)
    #expect(box.banners.map { $0.activate } == ["com.apple.finder", "com.apple.finder", nil])
}

@Test func externalMessageFollowsAppModeAndLimit() throws {
    let box = Sandbox()
    for _ in 0..<Hub.messagesPerMinute { #expect(send(box)?["shown"]?.bool == true) }
    #expect(send(box)?["reason"]?.string == "rate-limited")
    #expect(send(box, from: "other")?["shown"]?.bool == true)  // 보낸 쪽마다 따로 센다

    #expect(throws: CommandError.self) { try Apps.set("other", "message", "menu", box.ctx) }
    try Apps.set("other", "message", "ignore", box.ctx)
    #expect(send(box, from: "other")?["shown"]?.bool == false)
    #expect(box.banners.count == Hub.messagesPerMinute + 1)
}
