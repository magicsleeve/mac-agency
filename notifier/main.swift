// AgentNotifier: 시스템 알림을 띄우고 선택 결과를 stdout 한 줄로 돌려준다.
//
//   AgentNotifier --protocol 1 --id ID --title T [--subtitle S] --body B
//                 [--buttons none|yesno|always|reply] [--timeout SEC] [--activate BUNDLE_ID] [--lang ko|en]
//   AgentNotifier --protocol-info      지원하는 출력 프로토콜 버전을 출력
//
// 출력 프로토콜 v1: allow | always | deny | click | dismissed | timeout | unauthorized | reply:<텍스트, 줄바꿈은 \n>
// 모르는 --protocol 이면 unsupported-protocol 을 출력하고 끝난다. --protocol 이 없으면 v1로 본다.
// SIGTERM을 받으면 띄운 알림을 지우고 아무것도 출력하지 않고 끝난다.
import AppKit
import UserNotifications

let allowAction = "ALLOW"
let alwaysAction = "ALWAYS"
let denyAction = "DENY"
let replyAction = "REPLY"

func arg(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

func finish(_ result: String?, removing id: String) -> Never {
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: [id])
    center.removePendingNotificationRequests(withIdentifiers: [id])
    if let result = result {
        let line = result.replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n") + "\n"
        FileHandle.standardOutput.write(line.data(using: .utf8)!)
    }
    exit(0)
}

func activateTarget(then done: @escaping () -> Void) {
    guard let bundle = arg("--activate"),
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
        return done()
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
        DispatchQueue.main.async(execute: done)
    }
}

final class Delegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let id: String

    init(id: String) { self.id = id }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
        guard response.notification.request.identifier == id else { return }
        switch response.actionIdentifier {
        case allowAction: finish("allow", removing: id)
        case alwaysAction: finish("always", removing: id)
        case denyAction: finish("deny", removing: id)
        case replyAction:
            if let textResponse = response as? UNTextInputNotificationResponse {
                let escaped = textResponse.userText
                    .replacingOccurrences(of: "\r", with: "\n")
                    .replacingOccurrences(of: "\n", with: "\\n")
                finish("reply:" + escaped, removing: id)
            }
            finish("dismissed", removing: id)
        case UNNotificationDismissActionIdentifier:
            finish("dismissed", removing: id)
        default:
            activateTarget { finish("click", removing: self.id) }
        }
    }
}

let supportedProtocol = "1"
if CommandLine.arguments.contains("--protocol-info") {
    print(supportedProtocol)
    exit(0)
}
if let requested = arg("--protocol"), requested != supportedProtocol {
    print("unsupported-protocol")
    exit(0)
}
// 프로세스가 끝난 뒤 알림을 누르면 macOS가 인자 없이 앱을 다시 띄운다: 할 일 없음
guard let id = arg("--id"), let title = arg("--title"), let body = arg("--body") else {
    exit(0)
}
let timeout = Double(arg("--timeout") ?? "") ?? 0
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = Delegate(id: id)
app.delegate = delegate
let center = UNUserNotificationCenter.current()
center.delegate = delegate

signal(SIGTERM, SIG_IGN)
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigterm.setEventHandler { finish(nil, removing: id) }
sigterm.resume()

// 버튼 이름 언어: --lang (없으면 시스템 언어)
let language = arg("--lang") ?? (Locale.preferredLanguages.first?.hasPrefix("ko") == true ? "ko" : "en")
func L(_ ko: String, _ en: String) -> String { language == "ko" ? ko : en }

let allow = UNNotificationAction(identifier: allowAction, title: L("승인", "Approve"), options: [])
let always = UNNotificationAction(identifier: alwaysAction, title: L("항상 허용", "Always allow"), options: [])
let deny = UNNotificationAction(identifier: denyAction, title: L("거부", "Deny"), options: [.destructive])
let reply = UNTextInputNotificationAction(
    identifier: replyAction,
    title: L("답장", "Reply"),
    options: [],
    textInputButtonTitle: L("보내기", "Send"),
    textInputPlaceholder: L("다음 지시", "Next instruction")
)
let buttonSets: [String: [UNNotificationAction]] = [
    "yesno": [allow, deny],
    "always": [allow, always, deny],
    "none": [],
    "reply": [reply],
]
center.setNotificationCategories(Set(buttonSets.map { name, actions in
    UNNotificationCategory(identifier: name, actions: actions, intentIdentifiers: [], options: [.customDismissAction])
}))
let requestedButtons = arg("--buttons") ?? "yesno"
let category = buttonSets[requestedButtons] == nil ? "yesno" : requestedButtons

center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
    guard granted else {
        DispatchQueue.main.async { finish("unauthorized", removing: id) }
        return
    }
    let content = UNMutableNotificationContent()
    content.title = title
    content.subtitle = arg("--subtitle") ?? ""
    content.body = body
    content.sound = .default
    content.categoryIdentifier = category
    center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    if timeout > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish("timeout", removing: id) }
    }
}

app.run()
