import AppKit
import MacAgencyCore
import UserNotifications

// MARK: - 알림

/// 이 앱이 직접 띄우는 알림. 허브가 부른다(BannerPresenter). 승인·항상 허용·편집 자동 허용·거부·답장 버튼, 누르면 대상 앱으로 이동
final class Notifications: NSObject, UNUserNotificationCenterDelegate, BannerPresenter {
    static let shared = Notifications()
    static let allow = "ALLOW", always = "ALWAYS", acceptEdits = "ACCEPT_EDITS", deny = "DENY", reply = "REPLY"

    private struct Shown {
        let hub: Hub
        let activate: String?
    }

    private let center = UNUserNotificationCenter.current()
    private let lock = NSLock()
    private var shown: [String: Shown] = [:]
    private var categoriesLanguage = ""

    func start() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 버튼 이름은 등록할 때 정해지므로 언어가 바뀌면 다시 등록한다. 메인 스레드에서만
    private func registerCategories(_ language: String) {
        guard language != categoriesLanguage else { return }
        categoriesLanguage = language
        func T(_ ko: String, _ en: String) -> String { language == "ko" ? ko : en }
        let allow = UNNotificationAction(identifier: Self.allow, title: T("승인", "Approve"), options: [])
        let always = UNNotificationAction(identifier: Self.always, title: T("항상 허용", "Always allow"), options: [])
        let acceptEdits = UNNotificationAction(identifier: Self.acceptEdits, title: T("이 세션의 편집 자동 허용", "Auto-accept edits this session"),
                                               options: [])
        let deny = UNNotificationAction(identifier: Self.deny, title: T("거부", "Deny"), options: [.destructive])
        let reply = UNTextInputNotificationAction(identifier: Self.reply, title: T("답장", "Reply"), options: [],
                                                  textInputButtonTitle: T("보내기", "Send"),
                                                  textInputPlaceholder: T("다음 지시", "Next instruction"))
        let sets: [String: [UNNotificationAction]] = ["yesno": [allow, deny], "always": [allow, always, deny],
                                                     "edits": [allow, acceptEdits, deny], "none": [], "reply": [reply]]
        center.setNotificationCategories(Set(sets.map { name, actions in
            UNNotificationCategory(identifier: name, actions: actions, intentIdentifiers: [], options: [.customDismissAction])
        }))
    }

    func show(_ banner: Banner, _ hub: Hub) {
        DispatchQueue.main.async { [self] in
            registerCategories(banner.language)
            lock.lock()
            shown[banner.id] = Shown(hub: hub, activate: banner.activate)
            lock.unlock()
            let content = UNMutableNotificationContent()
            content.title = banner.title
            content.subtitle = banner.subtitle
            content.body = banner.body
            content.sound = .default
            content.categoryIdentifier = banner.buttons
            center.add(UNNotificationRequest(identifier: banner.id, content: content, trigger: nil))
            if banner.detached {
                // 기다리지 않는 알림은 정한 시간 뒤 거둔다 (기다리는 알림은 훅이 끝나면 허브가 거둔다)
                DispatchQueue.main.asyncAfter(deadline: .now() + banner.timeout) { [weak self] in self?.remove(banner.id) }
            }
        }
    }

    func remove(_ id: String) {
        lock.lock()
        shown[id] = nil
        lock.unlock()
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
        let id = response.notification.request.identifier
        lock.lock()
        let item = shown[id]
        lock.unlock()
        guard let item else { return }
        switch response.actionIdentifier {
        case Self.allow: item.hub.answered(banner: id, "allow")
        case Self.always: item.hub.answered(banner: id, "always")
        case Self.acceptEdits: item.hub.answered(banner: id, "accept_edits")
        case Self.deny: item.hub.answered(banner: id, "deny")
        case Self.reply: item.hub.answered(banner: id, "reply", text: (response as? UNTextInputNotificationResponse)?.userText ?? "")
        case UNNotificationDismissActionIdentifier: item.hub.answered(banner: id, "dismissed")
        default:
            // 알림 본문을 누름: 대상 앱을 앞으로 가져오고 창으로 이동(click)으로 끝낸다
            if let bundle = item.activate, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
                    item.hub.answered(banner: id, "click")
                }
            } else {
                item.hub.answered(banner: id, "click")
            }
        }
        remove(id)
    }
}
