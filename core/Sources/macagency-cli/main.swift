import Foundation
import MacAgencyCore

// macagency-cli 명령. MacAgency.app/Contents/MacOS/macagency-cli로 앱 안에 들어 있다. 아래 "macagency"는 이 명령이다.
//
// 설치 (앱의 [설치] 버튼과 같다)
//   macagency setup [--statusline]       이 앱을 ~/Applications에 복사하고 훅·MCP·자동 실행을 설치 (업데이트도 같음)
//   macagency remove                     설치한 것을 모두 지운다 (설정·기록은 남긴다)
//   macagency install [--agent A|all] [--dry-run] [--replace-claudebar] [--hook agent/module]
//   macagency uninstall [--agent A|all] [--dry-run]
//   macagency status | doctor [--json]
//   macagency app install|uninstall|restart [--dry-run]
//   macagency statusline install|uninstall [--dry-run]
// 에이전트가 실행하는 것
//   macagency statusline                 Claude Code 상태표시줄 (stdin 상태 JSON)
//   macagency mcp --agent <agent>        세션 고정 MCP 서버 (stdio)
// 메뉴 막대 앱과 같은 동작 (스크립트용)
//   macagency menu-state | settings [get | set <키> <값> | reset] | launch <agent> <폴더>
//   macagency apps [set <앱 id|default> <permission|stop|message> <default|notify|menu|ignore> | forget <앱 id>]
//   macagency pin add <id> | pin remove <agent> <session> | pin expired <agent> <session>
//   macagency expired clear <agent> <session> | warnings clear <key> <value>
//   macagency versions check <agent> | usage refresh-copilot|refresh-kiro|refresh-antigravity
//   macagency respond <id> <allow|always|accept_edits|deny|click|dismiss|reply> [--text 내용]
// 다른 프로그램이 부르는 것
//   macagency notify --title 제목 --message 내용 --from 보낸 쪽 [--activate 번들 id]

let args = Array(CommandLine.arguments.dropFirst())
let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
let ctx = Context(executable: executable)
// 명령은 바로 끝나므로 뒤에서 할 일(버전 확인·Copilot 한도)은 하지 않는다. 메뉴 막대 앱이 한다
Background.run = { _ in }

/// 이 실행 파일이 든 앱 (…/MacAgency.app). 앱 밖에서 빌드한 것이면 nil
let hostApp: String? = {
    let path = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
    guard let range = path.range(of: ".app/Contents/MacOS/") else { return nil }
    return String(path[..<range.lowerBound]) + ".app"
}()

func emit(_ value: JSON, indent: Int? = nil) { print(value.dumps(indent: indent)) }

func emitApps() { emit(["defaults": Apps.defaults(ctx), "apps": Apps.state(ctx)], indent: 2) }

func fail(_ command: String, _ error: Error, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("macagency \(command): \(error)\n".utf8))
    exit(code)
}

func usage(problem: String? = nil) -> Never {
    FileHandle.standardError.write(Data(((problem.map { "macagency: \($0)\n" } ?? "") + """
        usage: macagency setup [--statusline] | remove | install | uninstall | status | doctor | app | statusline | mcp
               macagency install [--agent A|all] [--dry-run] [--replace-claudebar] [--hook agent/module]
               macagency uninstall [--agent A|all] [--dry-run]
               macagency menu-state | settings | apps | launch | pin | expired | warnings | versions | usage | respond
               macagency notify --title T --message M --from ID [--activate BUNDLE_ID]

        """).utf8))
    exit(2)
}

/// 설치·제거 명령의 인자 검사: 모르는 인자(예: --help, 에이전트 이름만 쓴 것)나 값이 빠진 옵션이 있으면
/// 아무것도 하지 않고 사용법을 보인다. 예전엔 `uninstall --help`가 모든 에이전트 제거로 실행됐다
func checkOptions(_ flags: Set<String>, valued: Set<String> = [], from start: Int = 1) {
    var index = start
    while index < args.count {
        let arg = args[index]
        if valued.contains(arg) {
            guard index + 1 < args.count, !args[index + 1].hasPrefix("--") else { usage(problem: "\(arg)에 값이 없습니다") }
            index += 2
            continue
        }
        guard flags.contains(arg) else { usage(problem: arg == "--help" || arg == "-h" ? nil : "모르는 인자: \(arg)") }
        index += 1
    }
}

func option(_ name: String) -> String? {
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

func agents() -> [String] {
    let chosen = option("--agent") ?? "all"
    if chosen == "all" { return Hooks.agents }
    guard Hooks.agents.contains(chosen) else { usage(problem: "모르는 에이전트: \(chosen)") }
    return [chosen]
}

/// 다른 프로그램이 알림을 띄운다. 에이전트 훅 안에서도 부르므로 stdout에는 아무것도 쓰지 않고(문맥에 들어갈 수 있다),
/// 실패는 늘 1로 끝낸다(2는 Claude Code 훅이 "차단"으로 읽는다)
func notify(_ rest: [String]) -> Never {
    var message: JSONObject = ["type": "message"]
    var index = 0
    while index < rest.count {
        guard ["--title", "--message", "--from", "--activate"].contains(rest[index]), index + 1 < rest.count else {
            fail("notify", CommandError("모르는 인자이거나 값이 없습니다: \(rest[index])\n"
                + "usage: macagency-cli notify --title T --message M --from ID [--activate BUNDLE_ID]"))
        }
        message[String(rest[index].dropFirst(2))] = .string(rest[index + 1])
        index += 2
    }
    for key in ["title", "message", "from"] where (message[key]?.string ?? "").allSatisfy({ $0.isWhitespace }) {
        fail("notify", CommandError("--\(key)가 필요합니다"))
    }
    guard let reply = HubClient.ask(message, ctx) else { fail("notify", CommandError("MacAgency 앱이 꺼져 있거나 응답하지 않습니다")) }
    guard reply["type"]?.string == "ok" else { fail("notify", CommandError(reply["message"]?.string ?? "앱이 메시지를 받지 않았습니다")) }
    if let warning = reply["warning"]?.string { FileHandle.standardError.write(Data("macagency notify: \(warning)\n".utf8)) }
    exit(0)
}

let dryRun = args.contains("--dry-run")
var installer = Installer(ctx: ctx, app: hostApp)

switch (args.first ?? "", args.count) {
// ---- 설치
case ("setup", _):
    checkOptions(["--statusline"])
    guard let hostApp else { fail("setup", CommandError("MacAgency.app 안의 macagency-cli로 실행하세요 (app/package.sh로 만든 dist/MacAgency.app)")) }
    exit(installer.setup(from: hostApp, statusline: args.contains("--statusline"), emit: { print($0) }) ? 0 : 1)
case ("remove", 1):
    installer.remove(emit: { print($0) })
case ("install", _):
    checkOptions(["--dry-run", "--replace-claudebar"], valued: ["--agent", "--hook"])
    do {
        let results = try agents().map { try installer.installAgent($0, dryRun: dryRun, replaceClaudebar: args.contains("--replace-claudebar"),
                                                                     hook: option("--hook")) }
        emit(.array(results.map { .object($0) }), indent: 2)
        let refused = results.contains { ["refused", "unsupported-version"].contains($0["status"]?.string ?? "") }
        exit(refused && !dryRun ? 1 : 0)
    } catch { fail("install", error) }
case ("uninstall", _):
    checkOptions(["--dry-run"], valued: ["--agent"])
    do { emit(.array(try agents().map { .object(try installer.uninstallAgent($0, dryRun: dryRun)) }), indent: 2) } catch { fail("uninstall", error) }
case ("status", 1):
    emit(.object(Manifest.load(ctx)), indent: 2)
case ("doctor", _):
    let checks = installer.doctor()
    if args.contains("--json") {
        emit(.array(checks.map { ["level": .string($0.level), "subject": .string($0.subject), "message": .string($0.message)] }), indent: 2)
    } else {
        let marks = ["ok": "✓", "info": "·", "warn": "⚠", "error": "✗"]
        for check in checks { print("\(marks[check.level] ?? "·") \(check.subject.padding(toLength: max(10, check.subject.count), withPad: " ", startingAt: 0)) \(check.message)") }
    }
    exit(checks.contains { $0.level == "error" } ? 1 : 0)
case ("app", _) where args.count >= 2 && ["install", "uninstall", "restart"].contains(args[1]):
    checkOptions(["--dry-run"], from: 2)
    do { emit(.object(try installer.appOperation(args[1], dryRun: dryRun)), indent: 2) } catch { fail("app", error) }
case ("statusline", _) where args.count >= 2 && ["install", "uninstall"].contains(args[1]):
    checkOptions(["--dry-run"], from: 2)
    do { emit(.object(try installer.statusline(args[1], dryRun: dryRun)), indent: 2) } catch { fail("statusline", error) }
// ---- 에이전트가 실행
case ("statusline", 1):
    if let line = Statusline.run(FileHandle.standardInput.readDataToEndOfFile(), ctx) { print(line) }
case ("mcp", 3) where args[1] == "--agent" && Installer.mcpAgents.contains(args[2]):
    setvbuf(stdout, nil, _IOLBF, 0)
    Mcp.serve(args[2], ctx, readLine: { readLine(strippingNewline: true) }, write: { text in
        FileHandle.standardOutput.write(Data(text.utf8))
    })
// ---- 다른 프로그램이 실행
case ("notify", _):
    notify(Array(args.dropFirst()))
// ---- 메뉴 막대 앱과 같은 동작
case ("menu-state", 1):
    emit(MenuState.build(ctx))
case ("settings", _):
    do {
        switch Array(args.dropFirst()) {
        case [], ["get"]: emit(.object(UserSettings.load(ctx)), indent: 2)
        case let rest where rest.count == 3 && rest[0] == "set": emit(.object(try UserSettings.set(rest[1], rest[2], ctx)), indent: 2)
        case ["reset"]: emit(.object(try UserSettings.reset(ctx)), indent: 2)
        default: usage()
        }
    } catch { fail("settings", error, code: 2) }
case ("apps", 1):
    emitApps()
case ("apps", 5) where args[1] == "set":
    do { try Apps.set(args[2], args[3], args[4], ctx); emitApps() } catch { fail("apps", error, code: 2) }
case ("apps", 3) where args[1] == "forget":
    do { emit(["removed": .bool(try Apps.forget(args[2], ctx))]) } catch { fail("apps", error) }
case ("launch", 3):
    do { emit(.object(try Launch.launch(args[1], args[2], ctx))) } catch { fail("launch", error) }
case ("pin", 3) where args[1] == "add":
    do { emit(.object(try Pins.addFromRequest(args[2], ctx))) } catch { fail("pin", error) }
case ("pin", 4) where args[1] == "remove":
    emit(["removed": .bool(Pins.remove(args[2], args[3], ctx))])
case ("pin", 4) where args[1] == "expired":
    do { emit(.object(try Pins.addFromExpired(args[2], args[3], ctx))) } catch { fail("pin", error) }
case ("expired", 4) where args[1] == "clear":
    emit(["cleared": .bool(Sessions.clearExpired(args[2], args[3], ctx))])
case ("warnings", 4) where args[1] == "clear":
    do { try Health.clear(args[2], args[3], ctx) } catch { fail("warnings", error) }
case ("versions", 3) where args[1] == "check":
    emit(.object(Versions.check(args[2], ctx)))
case ("usage", 2) where args[1] == "refresh-copilot":
    var record = GithubQuota.refresh(ctx)
    record["detail"] = nil
    emit(.object(record))
    exit(record["data"]?.truthy == true ? 0 : 1)
case ("usage", 2) where args[1] == "refresh-kiro":
    var record = KiroQuota.refresh(ctx)
    record["detail"] = nil
    emit(.object(record))
    exit(record["data"]?.truthy == true ? 0 : 1)
case ("usage", 2) where args[1] == "refresh-antigravity":
    var record = AntigravityQuota.refresh(ctx)
    record["detail"] = nil
    emit(.object(record))
    exit(record["data"]?.truthy == true ? 0 : 1)
case ("respond", 3), ("respond", 5):
    var text = ""
    if args.count == 5 {
        guard args[3] == "--text" else { usage() }
        text = args[4]
    }
    do { try Pending.respond(args[1], args[2], text: text, ctx) } catch { fail("respond", error) }
default:
    usage()
}
