import Foundation
import MacAgencyCore

// macagency 명령 (Python bin/macagency와 같은 하위 명령). 메뉴 막대 앱은 라이브러리를 직접 부르고,
// 이 명령은 스크립트와 비교 테스트(tests/test_swift_menu.py)에서 쓴다.
//
//   macagency menu-state | settings [get | set <키> <값> | reset] | launch <agent> <폴더>
//   macagency pin add <id> | pin remove <agent> <session> | pin expired <agent> <session>
//   macagency expired clear <agent> <session> | warnings clear <key> <value>
//   macagency versions check <agent> | usage refresh-copilot
//   macagency respond <id> <allow|always|deny|click|dismiss|reply> [--text 내용]

let args = Array(CommandLine.arguments.dropFirst())
let ctx = Context(executable: Bundle.main.executablePath ?? CommandLine.arguments[0])
// 명령은 바로 끝나므로 뒤에서 할 일(버전 확인·Copilot 한도)은 하지 않는다. 메뉴 막대 앱이 한다
Background.run = { _ in }

func emit(_ value: JSON, indent: Int? = nil) { print(value.dumps(indent: indent)) }

func fail(_ command: String, _ error: Error, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("macagency \(command): \(error)\n".utf8))
    exit(code)
}

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: macagency menu-state | settings | launch | pin | expired | warnings | versions | usage | respond\n".utf8))
    exit(2)
}

switch (args.first ?? "", args.count) {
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
