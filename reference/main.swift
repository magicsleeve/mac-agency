// ClaudeNotifier: 버튼 달린 알림을 하나 띄우고, 사용자가 고른 결과를 stdout에 한 줄 출력한다.
//
//   ClaudeNotifier --id ID --title T [--subtitle S] --body B [--buttons yesno|always|none] [--timeout SEC]
//                  [--activate BUNDLE_ID]
//
// 출력: allow | always | deny | click | dismissed | timeout | unauthorized
// --activate: 본문을 누르면 그 앱을 앞으로 가져온다. `open -b 앱 프로젝트경로`는 JetBrains IDE가
// 열린 프로젝트를 다시 여는 작업을 시작해 IDE가 멈추거나 UI가 날아갔으므로, 앱 활성화만 한다.
// SIGTERM을 받으면 띄운 알림을 지우고 아무것도 출력하지 않고 끝난다.
// UNUserNotificationCenter는 앱 번들 안에서만 동작하므로 build.sh가 .app으로 묶는다.
import AppKit
import UserNotifications

let allowAction = "ALLOW"
let alwaysAction = "ALWAYS"
let denyAction = "DENY"

func arg(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func finish(_ result: String?, removing id: String) -> Never {
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    if let result = result {
        FileHandle.standardOutput.write((result + "\n").data(using: .utf8)!)
    }
    exit(0)
}

final class Delegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let id: String

    init(id: String) { self.id = id }

    // 앱이 떠 있는 동안에도 배너로 보이게 한다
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
        case UNNotificationDismissActionIdentifier: finish("dismissed", removing: id)
        default:
            activateTarget { finish("click", removing: self.id) }
        }
    }
}

// NSRunningApplication.activate()는 macOS 14+의 협조적 활성화에 막혀 (창 없는 이 앱은 활성 상태가 아니라)
// 아무 일도 일어나지 않았다. LaunchServices로 연다 = 경로 없는 `open -b`: 앱 활성화만, 프로젝트 열기 없음.
func activateTarget(then done: @escaping () -> Void) {
    guard let bundle = arg("--activate"),
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return done() }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
        DispatchQueue.main.async(execute: done)
    }
}

guard let id = arg("--id"), let title = arg("--title"), let body = arg("--body") else {
    // 프로세스가 끝난 뒤 알림을 누르면 macOS가 인자 없이 앱을 다시 띄운다: 할 일 없음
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

// 카테고리는 앱 전체에 공유되므로 (여러 세션이 동시에 띄워도 겹치지 않게) 고정된 세트를 매번 모두 등록한다
let allow = UNNotificationAction(identifier: allowAction, title: "승인", options: [])
let always = UNNotificationAction(identifier: alwaysAction, title: "항상 허용", options: [])
let deny = UNNotificationAction(identifier: denyAction, title: "거부", options: [.destructive])
let buttonSets: [String: [UNNotificationAction]] = [
    "yesno": [allow, deny],
    "always": [allow, always, deny],
    "none": [],
]
center.setNotificationCategories(Set(buttonSets.map { name, actions in
    UNNotificationCategory(identifier: name, actions: actions, intentIdentifiers: [], options: [.customDismissAction])
}))
let category = buttonSets[arg("--buttons") ?? ""] != nil ? arg("--buttons")! : "yesno"

center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
    guard granted else {
        DispatchQueue.main.async { finish("unauthorized", removing: id) }
        return
    }
    let content = UNMutableNotificationContent()
    content.title = title
    if let subtitle = arg("--subtitle") { content.subtitle = subtitle }
    content.body = body
    content.sound = .default
    content.categoryIdentifier = category
    center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    if timeout > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish("timeout", removing: id) }
    }
}

app.run()
