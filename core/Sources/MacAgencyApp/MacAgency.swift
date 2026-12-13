// macAgency 메뉴 막대 앱.
//
// 화면만 그린다. 무엇을 보여줄지는 MacAgencyCore의 MenuState.build가 JSON으로 정하고,
// 버튼은 MacAgencyCore(Pending.respond 등)를 부른다. 키체인에 접근하지 않는다.
// 훅·상태표시줄 명령은 이 앱의 허브(Hub, 소켓)로 요청·사용량을 보낸다. 알림도 이 앱이 띄운다(Notifications).
// 앱이 꺼져 있으면 macAgency는 관여하지 않는다. 허브가 바뀌었다고 알리면 즉시, 메뉴가 열려 있는 동안엔 30초마다 다시 읽는다.
import AppKit
import Combine
import Carbon.HIToolbox
import MacAgencyCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - menu-state schema 1

let supportedSchema = 1

struct SchemaProbe: Decodable { let schema: Int }

struct MenuState: Decodable {
    let schema: Int
    let generated_at: Double
    let pending_count: Int
    let warnings: [String]
    let dismissable_warnings: [DismissableWarning]?  // ✕로 지우는 경고: 훅 오류·에이전트 업데이트 (나중에 추가된 필드)
    let agents: [AgentState]
    let settings: SettingsState?  // 나중에 추가된 필드 (없으면 설정 화면을 숨긴다)
    let language: String?  // 나중에 추가된 필드
    let recent_folders: [String]?
    let update: UpdateInfo?  // 새 버전 (나중에 추가된 필드)
}

/// GitHub에 지금보다 높은 버전의 릴리즈가 있다
struct UpdateInfo: Decodable {
    let version: String
    let url: String
}

enum SettingValue: Decodable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        self = .string(try container.decode(String.self))
    }

    var arg: String {
        switch self {
        case .bool(let value): return value ? "true" : "false"
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .string(let value): return value
        }
    }

    /// 숫자 설정 값 (2.0처럼 정수로 읽힌 값도 포함)
    var number: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }
}

// MARK: - 언어 (한국어·영어)

/// 화면 언어. 화면 상태의 "language"(설정·시스템 언어로 정한 값)를 따른다. 읽기 전엔 시스템 언어.
var appLanguage: String = Locale.preferredLanguages.first(where: { $0.hasPrefix("ko") || $0.hasPrefix("en") })
    .map { $0.hasPrefix("ko") ? "ko" : "en" } ?? "en"

func L(_ ko: String, _ en: String) -> String { appLanguage == "ko" ? ko : en }

let supportedSettingsSchema = 1

struct DismissableWarning: Decodable, Hashable {
    let key: String
    let value: String
    let text: String
}

struct SettingsState: Decodable {
    let schema: Int
    let values: [String: SettingValue]
    let timeout_choices: [Int]
    let language_choices: [String]?
    let choices: [String: [Int]]?  // 숫자 선택지만 (language는 문자열이라 위 필드를 쓴다)

    enum CodingKeys: String, CodingKey { case schema, values, timeout_choices, language_choices, choices }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        values = try container.decode([String: SettingValue].self, forKey: .values)
        timeout_choices = try container.decode([Int].self, forKey: .timeout_choices)
        language_choices = try? container.decode([String].self, forKey: .language_choices)
        // choices에는 문자열 선택지(language)도 섞여 있다: 숫자 목록만 받는다
        let raw = (try? container.decode([String: [SettingValue]].self, forKey: .choices)) ?? [:]
        choices = raw.compactMapValues { list in
            let numbers = list.compactMap { value -> Int? in if case .int(let n) = value { return n } else { return nil } }
            return numbers.count == list.count ? numbers : nil
        }
    }
}

struct AgentState: Decodable, Identifiable {
    let id: String
    let label: String
    let installed: Bool
    let pending_count: Int
    let usage: [UsageRow]
    let pending: [PendingItem]
    let pins: [PinState]?  // 나중에 추가된 필드
    let can_launch: Bool?  // + 버튼 (나중에 추가된 필드)
    let starting: [StartingState]?
    let expired: [ExpiredItem]?  // 응답 시간이 지난 요청 (나중에 추가된 필드)
}

/// 응답 시간이 지나 훅이 끝났지만 세션은 아직 기다리는 요청. 입력은 막고 시간 초과를 표시한다
struct ExpiredItem: Decodable {
    let session: String
    let kind: String
    let title: String
    let body: String
    let actions: [String]
    let project: String
    let target_bundle: String?
    let at: Double
    let pinned: Bool
    let detail: String?
    /// timeout: 응답 시간이 지났다, handoff: 터미널에 있어서 에이전트 자체 프롬프트로 넘겼다 (없으면 timeout)
    let reason: String?
}

/// + 버튼으로 실행했지만 아직 세션 시작 훅이 오지 않은 것
struct StartingState: Decodable, Identifiable {
    let id: String
    let project: String
}

struct UsageRow: Decodable, Hashable {
    let label: String
    let percent: Double?
    let value: String
    let resets_at: Double?
    let as_of: Double?
    let note: String
}

struct PendingItem: Decodable, Identifiable {
    let id: String
    let kind: String
    let title: String
    let subtitle: String
    let body: String
    let actions: [String]
    let created: Double?
    let project: String
    let can_answer: Bool
    let session: String?  // 나중에 추가된 필드
    let pinned: Bool?
    let target_bundle: String?  // 나중에 추가된 필드
    let detail: String?  // 펼치면 보이는 전체 내용 (나중에 추가된 필드)
}

/// 고정(핀)한 세션. status: permission(?) | stop(!) | none(-)
struct PinState: Decodable, Identifiable {
    let session: String
    let project: String
    let cwd: String
    let target_bundle: String?
    let status: String
    let pending_id: String?
    let progress: ProgressState?  // 에이전트가 update_progress로 알린 진행 상황 (나중에 추가된 필드)
    var id: String { "pin:" + session }
}

/// state: running | done | stopped (완료 표시 없이 작업이 끝났거나 새 지시를 받음)
struct ProgressState: Decodable {
    let task: String
    let step: Int?
    let total_steps: Int?
    let state: String
    let at: Double?
}

// MARK: - 실행 도우미

enum Paths {
    /// 저장소에서 빌드한 앱만 저장소 경로를 안다. 내려받은 앱은 nil
    static let root: String? = Bundle.main.object(forInfoDictionaryKey: "MacAgencyRoot") as? String
    // 핵심 로직(Context)과 같은 환경변수를 따른다 (테스트용)
    static let env = ProcessInfo.processInfo.environment
    static let stateHome = env["MACAGENCY_HOME"] ?? NSHomeDirectory() + "/Library/Application Support/macagency"
    static let usage = stateHome + "/usage"
}

// MARK: - 내려받은 앱의 설치·제거

/// app/package.sh로 만든 앱은 훅(Contents/MacOS/macagency-hook)과 명령(macagency-cli)을 담고 있다.
/// 처음 열면 ~/Applications로 자기를 복사하고 훅·자동 실행을 설치한다(Installer.setup). 저장소 개발용 빌드는 해당 없음.
enum BundleSetup {
    static var isBundled: Bool {
        Paths.root == nil && FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Contents/MacOS/macagency-hook")
    }
    static var installer: Installer { Installer(ctx: coreContext) }

    /// 내려받은 자리(다운로드 폴더, 앱 이동 보호로 옮겨진 임시 경로 포함)에서 열었거나, 아직 자동 실행이 설치되지 않았다
    static var needsSetup: Bool {
        guard isBundled else { return false }
        let here = URL(fileURLWithPath: Bundle.main.bundlePath).resolvingSymlinksInPath().path
        let installed = URL(fileURLWithPath: installer.installedApp).resolvingSymlinksInPath().path
        return here != installed || !FileManager.default.fileExists(atPath: installer.launchAgentPath)
    }

    @MainActor static func offerSetup() {
        guard needsSetup else { return }
        NSApp.activate(ignoringOtherApps: true)
        let updating = FileManager.default.fileExists(atPath: installer.launchAgentPath)
        let alert = NSAlert()
        alert.messageText = updating ? L("MacAgency 업데이트", "Update MacAgency") : L("MacAgency 설치", "Install MacAgency")
        alert.informativeText = L("""
            • 앱을 ~/Applications에 복사해요.
            • 설치된 에이전트(Claude Code, Codex, Copilot, Antigravity, Kiro)에 훅을 등록해요. 바뀌는 설정 파일은 백업해요.
            • 로그인하면 메뉴 막대 앱이 자동으로 켜져요.
            """, """
            • Copies the app to ~/Applications.
            • Adds hooks to the agents you have (Claude Code, Codex, Copilot, Antigravity, Kiro). Changed config files are backed up.
            • Starts the menu bar app at login.
            """)
        let statusLine = NSButton(checkboxWithTitle: L("Claude Code 사용량 표시 (상태표시줄 연결, 다른 상태표시줄이 있으면 건너뜀)",
                                                       "Show Claude Code usage (uses the status line; skipped if you have one)"),
                                  target: nil, action: nil)
        statusLine.state = .on
        alert.accessoryView = statusLine
        alert.addButton(withTitle: updating ? L("업데이트", "Update") : L("설치", "Install"))
        alert.addButton(withTitle: L("종료", "Quit"))
        guard alert.runModal() == .alertFirstButtonReturn else { exit(0) }
        let withStatusline = statusLine.state == .on
        let source = Bundle.main.bundlePath
        runWithProgress(L("설치하는 중…", "Installing…"), { emit in
            var setup = installer
            return setup.setup(from: source, statusline: withStatusline, emit: emit)
        }) { ok, output in
            let done = NSAlert()
            done.messageText = ok ? L("설치했어요", "Installed") : L("설치하지 못했어요", "Installation failed")
            done.informativeText = ok
                ? L("메뉴 막대의 로봇 아이콘을 눌러 보세요. 알림을 허용하고, 시스템 설정 → 알림 → MacAgency에서 스타일을 '알림'으로 바꾸세요. 메뉴 막대 앱이 꺼져 있으면 알림·승인 요청을 받지 않아요. 이미 실행 중인 에이전트 세션은 다시 시작해야 적용돼요.",
                    "Click the robot in the menu bar. Allow notifications, and set System Settings → Notifications → MacAgency to Alerts. While the menu bar app is off, you get no notifications or approval requests. Restart agent sessions that are already running.")
                : L("아래 내용을 확인하세요.", "See the details below.")
            done.accessoryView = outputView(output)
            done.runModal()
            exit(ok ? 0 : 1)  // 설치된 앱은 자동 실행(launchd)으로 이미 떠 있다
        }
    }

    @MainActor static func offerUninstall() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("MacAgency를 제거할까요?", "Uninstall MacAgency?")
        alert.informativeText = L("에이전트 훅, MCP 서버, 상태표시줄 연결, 자동 실행, ~/Applications의 앱을 지워요. 설정과 기록(~/Library/Application Support/macagency)은 남아요.",
                                  "Removes the agent hooks, the MCP server, the status line, the login item and the app in ~/Applications. Settings and history (~/Library/Application Support/macagency) are kept.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("제거", "Uninstall"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // 마지막에 자동 실행을 내리면서 이 앱도 끝난다 (Installer.remove)
        runWithProgress(L("제거하는 중…", "Uninstalling…"), { emit in
            var remover = installer
            remover.remove(emit: emit)
            return true
        }) { _, _ in exit(0) }
    }

    @MainActor private static func runWithProgress(_ title: String, _ work: @escaping (@escaping (String) -> Void) -> Bool,
                                                   then: @escaping @MainActor (Bool, String) -> Void) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 70), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "MacAgency"
        let spinner = NSProgressIndicator(frame: NSRect(x: 20, y: 22, width: 24, height: 24))
        spinner.style = .spinning
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: title)
        label.frame = NSRect(x: 56, y: 25, width: 190, height: 20)
        panel.contentView?.addSubview(spinner)
        panel.contentView?.addSubview(label)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        Task.detached {
            final class Lines: @unchecked Sendable { var text = "" }
            let lines = Lines()
            let ok = work { line in lines.text += line + "\n" }
            let output = lines.text
            await MainActor.run {
                panel.close()
                then(ok, output)
            }
        }
    }

    @MainActor private static func outputView(_ text: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        scroll.hasVerticalScroller = true
        let view = NSTextView(frame: scroll.bounds)
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        view.autoresizingMask = [.width]
        scroll.documentView = view
        return scroll
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { BundleSetup.offerSetup() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appHub?.stop()  // 기다리던 훅은 연결이 끊긴 것을 보고 결정 없이 끝난다
    }
}

/// 이 앱의 허브 (훅·명령과 소켓으로 통신). 설치 창만 띄우는 내려받은 앱·화면 확인용 실행에서는 nil
nonisolated(unsafe) var appHub: Hub?

// MARK: - 알림

/// 이 앱이 직접 띄우는 알림. 허브가 부른다(BannerPresenter). 승인·항상 허용·거부·답장 버튼, 누르면 대상 앱으로 이동
final class Notifications: NSObject, UNUserNotificationCenterDelegate, BannerPresenter {
    static let shared = Notifications()
    static let allow = "ALLOW", always = "ALWAYS", deny = "DENY", reply = "REPLY"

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
        let deny = UNNotificationAction(identifier: Self.deny, title: T("거부", "Deny"), options: [.destructive])
        let reply = UNTextInputNotificationAction(identifier: Self.reply, title: T("답장", "Reply"), options: [],
                                                  textInputButtonTitle: T("보내기", "Send"),
                                                  textInputPlaceholder: T("다음 지시", "Next instruction"))
        let sets: [String: [UNNotificationAction]] = ["yesno": [allow, deny], "always": [allow, always, deny], "none": [], "reply": [reply]]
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

/// 핵심 로직(MacAgencyCore)의 환경. 상태 폴더 등은 환경변수(MACAGENCY_HOME 등)로 바꿀 수 있다 (테스트·화면 확인)
let coreContext = Context(executable: Bundle.main.executablePath ?? CommandLine.arguments[0], root: Paths.root)

/// 핵심 로직을 메인 스레드 밖에서 부른다. 실패하면 false
func core(_ work: @escaping () throws -> Void) async -> Bool {
    await Task.detached {
        do { try work(); return true } catch { return false }
    }.value
}

final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?

    init(path: String, onChange: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }
}

/// 설정 keyboard.dismiss_on_typing: 기다리는 요청의 대상 앱(세션을 연 터미널 등)에서 키를 누르면 그 요청을 끝낸다
/// (훅이 결정 없이 끝나 사용자가 에이전트 자체 프롬프트에서 답한다. Pending.typedIn).
/// 입력 모니터링 권한이 필요하다. 어떤 키인지는 읽지 않고 눌렸다는 사실과 맨 앞 앱만 본다. 대기 요청이 있을 때만 켠다.
/// 메인 스레드에서만 쓴다.
final class KeyboardWatcher {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var busy = false

    static var granted: Bool { CGPreflightListenEventAccess() }
    /// 시스템 권한 창. 앱마다 한 번만 뜨고, 그 뒤로는 시스템 설정에서 켜야 한다
    static func request() { _ = CGRequestListenEventAccess() }
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func update(active: Bool) {
        if active && Self.granted { start() } else { stop() }
    }

    private func start() {
        guard tap == nil else { return }
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info { Unmanaged<KeyboardWatcher>.fromOpaque(info).takeUnretainedValue().handle(type) }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        let runLoopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = runLoopSource
    }

    private func stop() {
        guard let port = tap else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard type == .keyDown, !busy, let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return }
        busy = true
        DispatchQueue.global().async {
            Pending.typedIn(bundle, coreContext)
            DispatchQueue.main.async { self.busy = false }
        }
    }

    deinit { stop() }
}

/// 설정 app.hotkey: 메뉴를 여닫는 전역 단축키. Carbon RegisterEventHotKey는 정한 조합만 받으므로
/// 손쉬운 사용·입력 모니터링 권한이 필요 없다. 다른 앱이 같은 조합을 먼저 등록했으면 실패한다. 메인 스레드에서만 쓴다.
final class MenuHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var current = ""
    private(set) var failed = false
    var suspended = false { didSet { apply(current, force: true) } }

    /// "ctrl+opt:46:M" → (키 코드, Carbon 수정키)
    static func parse(_ text: String) -> (UInt32, UInt32)? {
        let parts = text.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let code = UInt32(parts[1]) else { return nil }
        var mods: UInt32 = 0
        for mod in parts[0].split(separator: "+") {
            switch mod {
            case "cmd": mods |= UInt32(cmdKey)
            case "opt": mods |= UInt32(optionKey)
            case "ctrl": mods |= UInt32(controlKey)
            case "shift": mods |= UInt32(shiftKey)
            default: return nil
            }
        }
        return (code, mods)
    }

    /// 화면 표시: "ctrl+opt:46:M" → "⌃⌥M"
    static func display(_ text: String) -> String {
        let parts = text.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return "" }
        let mods = Set(parts[0].split(separator: "+").map(String.init))
        return (mods.contains("ctrl") ? "⌃" : "") + (mods.contains("opt") ? "⌥" : "") + (mods.contains("shift") ? "⇧" : "")
            + (mods.contains("cmd") ? "⌘" : "") + parts[2]
    }

    /// 눌린 키 → 저장 형식. cmd·opt·ctrl 중 하나가 없으면 nil
    static func encode(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: [String] = []
        if flags.contains(.command) { mods.append("cmd") }
        if flags.contains(.option) { mods.append("opt") }
        if flags.contains(.control) { mods.append("ctrl") }
        guard !mods.isEmpty else { return nil }
        if flags.contains(.shift) { mods.append("shift") }
        let names: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
                                        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        let label = names[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        guard !label.isEmpty, label.count <= 8, !label.contains(":") else { return nil }
        return mods.joined(separator: "+") + ":\(event.keyCode):" + label
    }

    func apply(_ text: String, force: Bool = false) {
        guard force || text != current else { return }
        current = text
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        failed = false
        guard !suspended, let (code, mods) = Self.parse(text) else { return }
        installHandler()
        var newRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4D41_4759), id: 1)  // 'MAGY'
        if RegisterEventHotKey(code, mods, id, GetApplicationEventTarget(), 0, &newRef) == noErr {
            ref = newRef
        } else {
            failed = true
        }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MenuHotKey.toggleMenu() }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// MenuBarExtra는 여는 API가 없어 상태 막대 버튼을 누른다
    static func toggleMenu() {
        func find(_ view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let button = view as? NSStatusBarButton { return button }
            for sub in view.subviews { if let button = find(sub) { return button } }
            return nil
        }
        for window in NSApp.windows where window.className.contains("StatusBarWindow") {
            if let button = find(window.contentView) {
                NSApp.activate(ignoringOtherApps: true)
                button.performClick(nil)
                return
            }
        }
    }
}

/// 메뉴 키보드 조작 (설정 app.keyboard_nav). 메뉴 창이 맨 앞일 때 그 창의 키만 본다(로컬 모니터라 권한이 필요 없다).
/// ⇥/⇧⇥ 에이전트 이동, 1–9 세션 아이콘(답장 입력칸 안에서는 ⌘1–9), ↩ 승인·보내기, ⌫ 취소, esc 메뉴 닫기.
/// 입력칸에서 쓰는 중이면 ↩·⌫·숫자는 입력칸으로 보낸다. 메인 스레드에서만 쓴다.
final class KeyboardNav: ObservableObject {
    enum Key: Equatable { case select(Int), enter, delete }
    struct Event { let agent: String; let key: Key }

    @Published var focusedAgent: String?
    @Published var active = false
    /// 다시 보내지 않는 이벤트 (구역이 새로 만들어져도 지난 승인을 되풀이하지 않게 @Published를 쓰지 않는다)
    let events = PassthroughSubject<Event, Never>()
    var agentOrder: [String] = []
    var chipCounts: [String: Int] = [:]
    var attention: [String: Bool] = [:]
    weak var window: NSWindow?
    private var monitor: Any?
    private var swallowed = Set<UInt16>()

    var navigable: [String] { agentOrder.filter { (chipCounts[$0] ?? 0) > 0 } }
    var editing: Bool { window?.firstResponder is NSText }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp {
                // 삼킨 키의 keyUp도 삼킨다 (짝 없는 keyUp을 창이 받으면 경고음이 날 수 있다)
                let swallow = self.swallowed.remove(event.keyCode) != nil
                return swallow ? nil : event
            }
            let result = self.handle(event)
            if result == nil { self.swallowed.insert(event.keyCode) }
            return result
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        swallowed.removeAll()
        focusedAgent = nil
    }

    /// 메뉴를 열 때: 기본 카드(먼저 볼 요청)가 있는 에이전트에 포커스
    func resetFocus() {
        focusedAgent = navigable.first { attention[$0] == true } ?? navigable.first
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        if window == nil, let candidate = event.window, candidate.className.contains("MenuBarExtra") { window = candidate }
        guard active, let window, event.window === window else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 53:  // esc
            DispatchQueue.main.async { MenuHotKey.toggleMenu() }
            return nil
        case 48:  // tab, shift-tab
            let list = navigable
            guard !list.isEmpty else { return nil }
            let step = flags.contains(.shift) ? -1 : 1
            let next = list.firstIndex(of: focusedAgent ?? "").map { ($0 + step + list.count) % list.count } ?? 0
            let target = list[next]
            DispatchQueue.main.async {
                if self.editing { window.makeFirstResponder(nil) }
                self.focusedAgent = target
            }
            return nil
        case 36, 76:  // return, enter
            if editing || !flags.isDisjoint(with: [.command, .option, .control, .shift]) { return event }
            send(.enter)
            return nil
        case 51, 117:  // delete, forward delete
            if editing || !flags.isDisjoint(with: [.command, .option, .control]) { return event }
            send(.delete)
            return nil
        default:
            break
        }
        guard flags.isDisjoint(with: [.option, .control, .shift]), let text = event.charactersIgnoringModifiers,
              let digit = Int(text), (1...9).contains(digit) else { return event }
        if editing && !flags.contains(.command) { return event }
        send(.select(digit - 1))
        return nil
    }

    /// 키는 삼키고 동작은 다음 차례에 한다 (모니터 안에서 메뉴 창을 닫거나 화면을 바꾸지 않게)
    private func send(_ key: Key) {
        guard let agent = focusedAgent ?? navigable.first else { return }
        DispatchQueue.main.async {
            self.focusedAgent = agent
            self.events.send(Event(agent: agent, key: key))
        }
    }
}

/// 이 뷰가 들어 있는 창을 알려 준다 (키 이벤트가 메뉴 창의 것인지 가리는 데 쓴다)
/// 창에 붙는 순간(viewDidMoveToWindow) 알린다: 만들 때는 아직 창이 없을 수 있다
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    final class Probe: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found?(window)
        }
    }

    func makeNSView(context: NSViewRepresentableContext<WindowReader>) -> Probe {
        let view = Probe()
        view.found = found
        return view
    }
    func updateNSView(_ view: Probe, context: NSViewRepresentableContext<WindowReader>) {
        view.found = found
        if let window = view.window { found(window) }
    }
}

// MARK: - 상태

@MainActor
final class Store: ObservableObject {
    @Published var state: MenuState?
    @Published var error: String?
    @Published var busy: Set<String> = []
    @Published var settings: [String: SettingValue] = [:]
    private var watchers: [DirectoryWatcher] = []
    private let keyboard = KeyboardWatcher()
    let hotKey = MenuHotKey()
    @Published var hotKeyFailed = false
    private var timer: Timer?
    private var scheduled = false
    private var activation: NSObjectProtocol?

    init() {
        watchers = [
            DirectoryWatcher(path: Paths.usage) { [weak self] in self?.scheduleRefresh() },
        ]
        // 완료한 진행 상황은 그 세션의 터미널로 돌아오면 지운다 (앱 전환 알림, 권한 불필요)
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundle = app.bundleIdentifier else { return }
            appHub?.setFrontmost(bundle)  // 기다리는 훅이 lsappinfo 없이 맨 앞 앱을 안다
            self?.appActivated(bundle)
        }
        startHub()
        scheduleRefresh()
    }

    /// 대기열·알림·사용량을 맡는 허브를 띄운다. 설치 창을 띄우는 내려받은 앱과 화면 확인용 실행(--snapshot, --icon)은 띄우지 않는다
    private func startHub() {
        let args = CommandLine.arguments
        guard appHub == nil, !args.contains("--snapshot"), !args.contains("--icon"), !BundleSetup.needsSetup else { return }
        Notifications.shared.start()
        if let hub = Hub.start(coreContext, presenter: Notifications.shared) {
            hub.onChange = { [weak self] in Task { @MainActor in self?.scheduleRefresh() } }
            hub.setFrontmost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            appHub = hub
        } else {
            // 업데이트로 다시 시작할 때 이전 앱이 아직 소켓을 쥐고 있을 수 있다. 잠시 뒤 다시 시도한다
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                Task { @MainActor in self?.startHub() }
            }
        }
    }

    /// 맨 앞에 "터미널로 돌아왔다고 볼 시간" 동안 머물면 그 앱이 터미널인 세션의 완료한 진행 상황을 지운다
    private func appActivated(_ bundle: String) {
        let delay: Double
        switch settings["focus.return_delay_seconds"] {
        case .double(let value)?: delay = value
        case .int(let value)?: delay = Double(value)
        default: delay = 2
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle else { return }
            Task { @MainActor in
                let cleared = await Task.detached { Pins.clearDoneProgress(frontmost: bundle, coreContext) }.value
                if cleared { self?.scheduleRefresh() }
            }
        }
    }

    var pendingCount: Int { state?.pending_count ?? 0 }
    var hasWarnings: Bool {
        !(state?.warnings.isEmpty ?? true) || !(state?.dismissable_warnings?.isEmpty ?? true) || error != nil
    }

    func clearWarning(_ warning: DismissableWarning) {
        Task {
            _ = await core { try Health.clear(warning.key, warning.value, coreContext) }
            await refresh()
        }
    }

    func scheduleRefresh() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            Task { @MainActor in
                self?.scheduled = false
                await self?.refresh()
            }
        }
    }

    func refresh() async {
        let data = await Task.detached { Data(MacAgencyCore.MenuState.build(coreContext).dumps().utf8) }.value
        do {
            let probe = try JSONDecoder().decode(SchemaProbe.self, from: data)
            guard probe.schema == supportedSchema else {
                error = L("화면 형식 v\(probe.schema)를 모릅니다 — 앱을 다시 빌드하세요 (app/build.sh)",
                          "Unknown state format v\(probe.schema) — rebuild the app (app/build.sh)")
                return
            }
            let decoded = try JSONDecoder().decode(MenuState.self, from: data)
            if let language = decoded.language { appLanguage = language }
            state = decoded
            if let loaded = state?.settings, loaded.schema == supportedSettingsSchema { settings = loaded.values }
            error = nil
            keyboard.update(active: settings["keyboard.dismiss_on_typing"] == .bool(true) && pendingCount > 0)
            updateHotKey()
        } catch {
            self.error = L("상태 형식 오류: ", "State format error: ") + error.localizedDescription
        }
    }

    func menuOpened() {
        scheduleRefresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh() }
        }
    }

    func menuClosed() {
        timer?.invalidate()
        timer = nil
    }

    func intSetting(_ key: String, _ fallback: Int) -> Int {
        if case .int(let value)? = settings[key] { return value }
        return fallback
    }

    func launch(agent: String, folder: String) {
        Task {
            let ok = await core { try Launch.launch(agent, folder, coreContext) }
            if !ok { error = L("새 세션을 열지 못했습니다 — 설정의 시작 명령을 확인하세요", "Couldn't start a session — check the launch command in Settings") }
            await refresh()
        }
    }

    /// 폴더 선택 창. 메뉴 창은 포커스를 잃으면 닫히므로 앱을 앞으로 가져온 뒤 띄운다
    func chooseFolderAndLaunch(agent: String) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("여기서 시작", "Start here")
        panel.message = L("새 세션을 시작할 폴더를 고르세요", "Choose a folder for the new session")
        if panel.runModal() == .OK, let url = panel.url {
            launch(agent: agent, folder: url.path)
        }
    }

    /// 답장 창이 닫힌 '!' 세션: 그 세션의 터미널(herdr·Terminal·iTerm)에 직접 입력한다
    func pinExpired(agent: String, session: String) {
        Task {
            let ok = await core { try Pins.addFromExpired(agent, session, coreContext) }
            if !ok { error = L("고정하지 못했습니다", "Couldn't pin") }
            await refresh()
        }
    }

    func clearExpired(agent: String, session: String) {
        Task {
            _ = await core { Sessions.clearExpired(agent, session, coreContext) }
            await refresh()
        }
    }

    func pin(_ item: PendingItem) {
        Task {
            let id = item.id
            let ok = await core { try Pins.addFromRequest(id, coreContext) }
            if !ok { error = L("고정하지 못했습니다", "Couldn't pin") }
            await refresh()
        }
    }

    func unpin(agent: String, session: String) {
        Task {
            _ = await core { Pins.remove(agent, session, coreContext) }
            await refresh()
        }
    }

    func updateHotKey() {
        if case .string(let text)? = settings["app.hotkey"] { hotKey.apply(text) } else { hotKey.apply("") }
        hotKeyFailed = hotKey.failed
    }

    func setSetting(_ key: String, _ value: SettingValue) {
        settings[key] = value  // 바로 화면에 반영하고, 저장 결과는 새로고침으로 맞춘다
        // 키 입력 감지를 켤 때 입력 모니터링 권한을 요청한다 (설치 때가 아니라)
        if key == "keyboard.dismiss_on_typing" && value == .bool(true) && !KeyboardWatcher.granted { KeyboardWatcher.request() }
        Task {
            let text = value.arg
            let ok = await core { try UserSettings.set(key, text, coreContext) }
            if !ok { error = L("설정을 저장하지 못했습니다", "Couldn't save the setting") + " (\(key))" }
            await refresh()
        }
    }

    func resetSettings() {
        Task {
            _ = await core { try UserSettings.reset(coreContext) }
            await refresh()
        }
    }

    func respond(_ item: PendingItem, _ action: String, text: String? = nil) {
        busy.insert(item.id)
        let id = item.id
        Task {
            let ok = await core { try Pending.respond(id, action, text: text ?? "", coreContext) }
            if !ok { error = L("응답하지 못했습니다 — 이미 처리된 요청일 수 있어요", "Couldn't respond — the request may already be handled") }
            busy.remove(item.id)
            await refresh()
        }
    }
}

// MARK: - 화면

func countdown(to target: Double, now: Date) -> String {
    let seconds = max(0, Int(target - now.timeIntervalSince1970))
    if seconds == 0 { return L("초기화됨", "Reset") }
    let days = seconds / 86400, hours = seconds % 86400 / 3600, minutes = seconds % 3600 / 60
    if days > 0 { return L("\(days)일 \(hours)시간 후", "in \(days)d \(hours)h") }
    if hours > 0 { return String(format: L("%d시간 %02d분 후", "in %dh %02dm"), hours, minutes) }
    return String(format: L("%d분 %02d초 후", "in %dm %02ds"), minutes, seconds % 60)
}

/// 설정의 [로그 파일 열기]: Finder에서 hook.log를 선택해 보여 준다 (없으면 로그 폴더를 연다)
func revealLogFile() {
    let path = coreContext.logFile
    if FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    } else {
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: folder))
    }
}

func ago(_ time: Double?, now: Date = Date()) -> String? {
    guard let time = time else { return nil }
    let minutes = Int(now.timeIntervalSince1970 - time) / 60
    if minutes < 10 { return nil }  // 최근 값이면 굳이 표시하지 않는다
    if minutes < 60 { return L("\(minutes)분 전 기준", "as of \(minutes)m ago") }
    if minutes < 1440 { return L("\(minutes / 60)시간 전 기준", "as of \(minutes / 60)h ago") }
    return L("\(minutes / 1440)일 전 기준", "as of \(minutes / 1440)d ago")
}

func barColor(_ percent: Double) -> Color {
    percent >= 90 ? .red : percent >= 70 ? .orange : .blue
}

/// 사용률 막대. 메뉴 창이 비활성일 때도 색이 빠지지 않게 직접 그린다
struct UsageBar: View {
    let percent: Double
    var color: Color?  // 없으면 사용률에 따라 (진행 막대는 상태 색)

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(color ?? barColor(percent))
                    .frame(width: geometry.size.width * CGFloat(min(max(percent, 0), 100) / 100))
            }
        }
        .frame(height: 6)
    }
}

struct UsageRowView: View {
    let row: UsageRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(row.label).font(.caption).lineLimit(1).frame(width: 100, alignment: .leading)
                if let percent = row.percent {
                    UsageBar(percent: percent).frame(maxWidth: .infinity)
                    Text("\(Int(percent.rounded()))%").font(.caption.monospacedDigit()).frame(width: 36, alignment: .trailing)
                } else {
                    Text(row.value.isEmpty ? row.note : row.value).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                if let reset = row.resets_at {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(countdown(to: reset, now: context.date))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(width: 96, alignment: .trailing)
                }
            }
            let notes = [row.percent != nil || !row.value.isEmpty ? row.note : "", ago(row.as_of) ?? ""].filter { !$0.isEmpty }
            if !notes.isEmpty {
                Text(notes.joined(separator: " · ")).font(.caption2).foregroundStyle(.tertiary).padding(.leading, 108)
            }
        }
    }
}

struct PinButton: View {
    let pinned: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: pinned ? "pin.fill" : "pin").foregroundStyle(pinned ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless)
        .help(pinned ? L("고정 해제", "Unpin") : L("이 세션을 메뉴에 고정", "Pin this session to the menu"))
    }
}

/// 에이전트가 떠 있는 앱(터미널)을 앞으로 가져온다
func openApp(_ bundle: String?) {
    guard let bundle = bundle, !bundle.isEmpty,
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
}

/// 카드 머리의 창으로 이동 아이콘 (핀 옆, 항상 보인다)
struct WindowButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "macwindow.and.cursorarrow").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(enabled ? L("창으로 이동", "Open window") : L("어느 창인지 몰라요", "Window unknown"))
    }
}

struct PendingCard: View {
    @EnvironmentObject var store: Store
    let agent: String
    let item: PendingItem
    var waiting: Int = 1  // 같은 세션에서 기다리는 요청 수 (이것 포함)
    var keepShown: () -> Void = {}  // 핀을 바꿔 아이콘 순서가 바뀌어도 이 카드를 계속 보이게 한다
    var collapse: () -> Void = {}  // 카드만 접는다 (고정한 세션의 ✕)
    var autoFocus = false  // 키보드 포커스가 이 에이전트에 있으면 답장 입력칸에 바로 포커스
    var focusTick = 0  // 바뀌면 답장 입력칸에 포커스 (입력칸 밖에서 ↩)
    @State private var reply = ""
    @FocusState private var replyFocused: Bool

    var body: some View {
        let busy = store.busy.contains(item.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title.isEmpty ? (item.kind == "stop" ? L("작업 완료", "Task complete") : L("승인 요청", "Permission request")) : item.title)
                    .font(.subheadline.bold()).lineLimit(2)
                Spacer()
                if let created = item.created {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(elapsed(since: created, now: context.date)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let session = item.session, !session.isEmpty, item.can_answer {
                    let pinned = item.pinned ?? false
                    PinButton(pinned: pinned) {
                        keepShown()
                        if pinned { store.unpin(agent: agent, session: session) } else { store.pin(item) }
                    }
                }
                // 버튼으로 답할 수 있는 요청은 대기를 그대로 두고 창만 연다 (창에서 답하면 훅이 알아챈다).
                // 버튼이 없는 요청(질문·플랜 승인 등)은 창에서 답해야 하므로 대기를 끝내고 연다.
                WindowButton(enabled: true) {
                    if answerable { openApp(item.target_bundle) } else { store.respond(item, "click") }
                }
                .disabled(busy)
                // ✕ (항상 보인다): 결정·답장 없이 훅을 끝낸다. 승인 요청은 터미널 프롬프트로 넘어가고, 작업 완료는 그대로 멈춘다.
                // 고정한 세션이어도 같다(예전엔 카드만 접어 훅이 남았고, 닫았는데 안 사라진다는 혼란이 있었다). 고정 아이콘은 남는다.
                // 응답할 수 없는 항목(모르는 schema)만 카드를 접는다
                Button { if item.can_answer { store.respond(item, "dismiss") } else { collapse() } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(!item.can_answer ? L("카드 접기", "Collapse")
                      : item.kind == "permission" ? L("닫기 — 터미널에서 답해요", "Dismiss — answer in the terminal") : L("닫기", "Dismiss"))
                .disabled(busy)
            }
            if !item.project.isEmpty || waiting > 1 {
                HStack {
                    Text(item.project).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if waiting > 1 {
                        Text(L("이 세션 대기 \(waiting)건 · 처리하면 다음 건", "\(waiting) waiting in this session · next after this"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if !item.body.isEmpty {
                CardBody(summary: item.body, detail: item.detail, title: [item.title, item.project].filter { !$0.isEmpty }.joined(separator: " · "))
            }
            if !item.can_answer {
                Text(L("다른 버전의 MacAgency가 만든 요청이에요. 터미널에서 응답하세요.",
                       "Created by a different MacAgency version. Answer in the terminal.")).font(.caption).foregroundStyle(.orange)
            } else if item.actions.contains("allow") || item.actions.contains("deny") {
                HStack {
                    Spacer()
                    if item.actions.contains("deny") {
                        Button(L("취소", "Deny")) { store.respond(item, "deny") }
                    }
                    if item.actions.contains("allow") {
                        Button(L("승인", "Approve")) { store.respond(item, "allow") }.buttonStyle(.borderedProminent)
                    }
                }
                .disabled(busy)
            } else if item.actions.contains("reply") {
                HStack {
                    TextField(L("다음 지시", "Next instruction"), text: $reply).textFieldStyle(.roundedBorder).onSubmit(send)
                        .focused($replyFocused)
                    Button(L("보내기", "Send"), action: send).disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .disabled(busy)
            } else {
                Text(L("이 요청은 창에서 답해요 — 위의 창 아이콘을 누르세요.", "Answer this one in its window — use the window icon above."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .onAppear { if autoFocus && isReply { DispatchQueue.main.async { replyFocused = true } } }
        .onChange(of: autoFocus) { focused in replyFocused = focused && isReply }
        .onChange(of: focusTick) { _ in if isReply { replyFocused = true } }
    }

    private var isReply: Bool { item.can_answer && item.actions.contains("reply") && !item.actions.contains("allow") }

    private var answerable: Bool {
        !item.can_answer || ["allow", "deny", "reply"].contains(where: item.actions.contains)
    }

    private func send() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.respond(item, "reply", text: text)
        reply = ""
    }

    private func elapsed(since created: Double, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince1970 - created))
        if seconds < 60 { return L("방금", "just now") }
        if seconds < 3600 { return L("\(seconds / 60)분 전", "\(seconds / 60)m ago") }
        return L("\(seconds / 3600)시간 \(seconds % 3600 / 60)분 전", "\(seconds / 3600)h \(seconds % 3600 / 60)m ago")
    }
}

/// 카드 본문: 평소엔 요약 3줄, 누르면 전체 내용(detail)을 펼친다. 전체 내용이 없으면 요약을 끝까지 보여 준다
/// 카드 내용 전체를 보는 창. 메뉴 막대 팝오버는 작아서 긴 메시지·명령을 다 볼 수 없다.
/// 창 하나를 다시 쓴다(다른 카드를 누르면 내용이 바뀐다). 크기·위치는 기억한다
@MainActor
enum DetailWindow {
    private static var window: NSWindow?

    static func show(title: String, text: String) {
        let scroll = NSTextView.scrollableTextView()
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
            textView.textColor = .labelColor
            textView.textContainerInset = NSSize(width: 10, height: 10)
            textView.string = text
        }
        let window = self.window ?? {
            let created = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            created.isReleasedWhenClosed = false
            created.center()
            created.setFrameAutosaveName("MacAgencyDetail")
            return created
        }()
        window.title = title
        window.contentView = scroll
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct CardBody: View {
    let summary: String
    let detail: String?
    var title = ""

    private var full: String {
        if let detail = detail, !detail.isEmpty { return detail }
        return summary
    }

    /// 더 볼 것이 있을 때만 펼치기를 보인다 (전체 내용이 요약과 다르거나, 요약이 3줄을 넘길 만큼 길 때)
    private var hasMore: Bool {
        full != summary || summary.count > 120 || summary.split(separator: "\n").count > 3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(summary)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasMore {
                HStack(spacing: 2) {
                    Spacer()
                    Image(systemName: "macwindow")
                    Text(L("전체 보기", "Show all"))
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
        .onTapGesture { if hasMore { DetailWindow.show(title: title.isEmpty ? "MacAgency" : title, text: full) } }
        .help(hasMore ? L("눌러서 새 창으로 전체 보기", "Click to open everything in a window") : "")
    }
}

/// 응답 시간이 지난 요청: 내용은 그대로 보여 주되 입력은 막고, 창으로 이동해 답하도록 빨간색으로 안내한다
struct ExpiredCard: View {
    @EnvironmentObject var store: Store
    let agent: String
    let item: ExpiredItem
    var collapse: () -> Void = {}
    private var handedOff: Bool { item.reason == "handoff" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title.isEmpty ? (item.kind == "stop" ? L("작업 완료", "Task complete") : L("승인 요청", "Permission request")) : item.title)
                    .font(.subheadline.bold()).lineLimit(2)
                Spacer()
                PinButton(pinned: item.pinned) {
                    if item.pinned { store.unpin(agent: agent, session: item.session) } else { store.pinExpired(agent: agent, session: item.session) }
                }
                WindowButton(enabled: !(item.target_bundle ?? "").isEmpty) { openApp(item.target_bundle) }
                Button { if item.pinned { collapse() } else { store.clearExpired(agent: agent, session: item.session) } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless).help(item.pinned ? L("카드 접기", "Collapse") : L("닫기", "Dismiss"))
            }
            if !item.project.isEmpty {
                Text(item.project).font(.caption).foregroundStyle(.secondary)
            }
            if !item.body.isEmpty {
                CardBody(summary: item.body, detail: item.detail, title: [item.title, item.project].filter { !$0.isEmpty }.joined(separator: " · "))
            }
            if item.actions.contains("allow") || item.actions.contains("deny") {
                HStack {
                    Spacer()
                    if item.actions.contains("deny") { Button(L("취소", "Deny")) {} }
                    if item.actions.contains("allow") { Button(L("승인", "Approve")) {}.buttonStyle(.borderedProminent) }
                }
                .disabled(true)
            } else if item.actions.contains("reply") {
                HStack {
                    TextField(L("다음 지시", "Next instruction"), text: .constant("")).textFieldStyle(.roundedBorder)
                    Button(L("보내기", "Send")) {}
                }
                .disabled(true)
            }
            if handedOff {
                Label(L("터미널로 넘겼어요 — 터미널에서 답하세요", "Handed to the terminal — answer it there"), systemImage: "terminal")
                    .font(.caption.bold()).foregroundStyle(.orange)
            } else {
                Label(L("응답 시간이 지났어요 — 창으로 이동해서 답하세요", "Response time ran out — open the window to answer"),
                      systemImage: "clock.badge.exclamationmark")
                    .font(.caption.bold()).foregroundStyle(.red)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke((handedOff ? Color.orange : Color.red).opacity(0.5), lineWidth: 1))
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.bold())
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.25)))
    }
}

/// 에이전트 줄의 아이콘 하나: 대기 요청이거나, 고정한 세션
/// 아이콘 하나 = 세션 하나. 에이전트는 승인을 한 번에 하나씩만 받으므로, 같은 세션의 여러 요청은
/// 맨 앞 것(승인 대기 먼저, 오래된 것부터)만 보여주고 나머지는 그것이 처리되면 이어서 올라온다
enum ChipEntry: Identifiable {
    case request(PendingItem, pinned: Bool, waiting: Int)
    case expired(ExpiredItem)
    case idle(PinState)

    var id: String {
        switch self {
        case .request(let item, _, _): return item.session.flatMap { $0.isEmpty ? nil : "session:" + $0 } ?? item.id
        case .expired(let item): return "session:" + item.session
        case .idle(let pin): return "session:" + pin.session  // 요청이 오고 가도 같은 세션이면 선택이 유지된다
        }
    }

    /// 접기(✕) 기억용: 내용이 바뀌면(새 요청) 다시 보인다
    var contentKey: String {
        switch self {
        case .request(let item, _, _): return "request:" + item.id
        case .expired(let item): return "expired:\(item.session):\(item.at)"
        case .idle(let pin): return pin.id + (pin.progress?.at.map { ":progress:\($0)" } ?? "")  // 새 진행 보고면 다시 보인다
        }
    }

    /// 진행 상황을 알린 고정 세션: 다른 요청이 없으면 기본으로 그 카드를 보여 준다
    var hasProgress: Bool {
        if case .idle(let pin) = self { return pin.progress != nil }
        return false
    }

    var needsAttention: Bool {
        if case .idle = self { return false }
        return true
    }
}

/// 승인 대기 ?(주황), 답장 대기 !(파랑), 고정한 세션이 대기 중이 아니면 -(회색). 고정한 것엔 작은 핀 표시.
/// 누르면 아래 카드가 그것으로 바뀐다
struct PendingChip: View {
    let entry: ChipEntry
    let selected: Bool
    var number: Int? = nil  // 키보드 포커스가 있는 에이전트에서만 번호(1–9)를 붙인다
    let select: () -> Void

    var body: some View {
        let (symbol, color, pinned, help): (String, Color, Bool, String) = {
            switch entry {
            case .request(let item, let pinned, _):
                let approval = item.kind == "permission"
                let title = item.title.isEmpty ? (approval ? L("승인 요청", "Permission request") : L("작업 완료", "Task complete")) : item.title
                return (approval ? "?" : "!", approval ? .orange : .blue, pinned, item.project.isEmpty ? title : "\(title) · \(item.project)")
            case .expired(let item):
                let handedOff = item.reason == "handoff"
                let suffix = handedOff ? L(" · 터미널에서 답하세요", " · answer in the terminal") : L(" · 응답 시간 초과", " · response time ran out")
                return (item.kind == "permission" ? "?" : "!", handedOff ? .orange : .red, item.pinned,
                        (item.project.isEmpty ? item.title : "\(item.title) · \(item.project)") + suffix)
            case .idle(let pin):
                // 알림·요청은 끝났지만 세션이 아직 기다리는 상태면 ?/! 를 유지한다
                switch pin.status {
                case "permission": return ("?", .orange, true, L("\(pin.project) · 터미널에서 승인 대기", "\(pin.project) · waiting for approval in the terminal"))
                case "stop": return ("!", .blue, true, L("\(pin.project) · 다음 지시 대기", "\(pin.project) · waiting for your next message"))
                default: return ("–", .gray, true, L("\(pin.project) · 진행 중", "\(pin.project) · working"))
                }
            }
        }()
        Button(action: select) {
            Text(symbol)
                .font(.caption.bold().monospaced())
                .frame(width: 18, height: 18)
                .background(Circle().fill(color.opacity(selected ? 0.85 : 0.25)))
                .overlay(Circle().stroke(color, lineWidth: selected ? 0 : 1).opacity(0.6))
                .overlay(alignment: .topTrailing) {
                    if pinned {
                        Image(systemName: "pin.fill").font(.system(size: 6)).offset(x: 2, y: -2)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let number {
                        Text("\(number)").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary).offset(x: 4, y: 3)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// + 버튼: 최근 폴더 또는 다른 폴더를 골라 새 터미널에서 에이전트를 실행한다 (시작되면 '!'로 고정)
struct LaunchButton: View {
    @EnvironmentObject var store: Store
    let agent: String

    var body: some View {
        Menu {
            let folders = store.state?.recent_folders ?? []
            if !folders.isEmpty {
                Section(L("최근 폴더", "Recent folders")) {
                    ForEach(folders, id: \.self) { folder in
                        Button((folder as NSString).lastPathComponent + "  —  " + (folder as NSString).abbreviatingWithTildeInPath) {
                            store.launch(agent: agent, folder: folder)
                        }
                    }
                }
            }
            Button(L("다른 폴더…", "Other folder…")) { store.chooseFolderAndLaunch(agent: agent) }
        } label: {
            Image(systemName: "plus").font(.caption.bold())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("새 세션", "New session"))
    }
}

/// 고정한 세션에 대기 요청이 없을 때의 카드
struct PinnedCard: View {
    @EnvironmentObject var store: Store
    let agent: String
    let pin: PinState
    var close: () -> Void = {}  // 카드만 닫는다 (고정은 그대로)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(pin.project.isEmpty ? L("고정한 세션", "Pinned session") : pin.project).font(.subheadline.bold())
                Spacer()
                PinButton(pinned: true) { store.unpin(agent: agent, session: pin.session) }
                WindowButton(enabled: !(pin.target_bundle ?? "").isEmpty) { openApp(pin.target_bundle) }
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless).help(L("카드 닫기 (고정은 유지)", "Close card (stays pinned)"))
            }
            if let progress = pin.progress { ProgressBlock(progress: progress) }
            // 진행 상황이 있으면 "진행 중이에요"는 겹치므로 기다리는 상태(stop·permission)만 보인다
            if pin.progress == nil || pin.status == "stop" || pin.status == "permission" {
            Text(pin.status == "stop"
                 ? L("작업을 마치고 다음 지시를 기다려요. 창으로 이동해서 입력하세요.", "Finished and waiting for your next message. Open the window to type it.")
                 : pin.status == "permission"
                 ? L("터미널에서 승인을 기다려요.", "Waiting for approval in the terminal.")
                 : L("진행 중이에요.", "Working."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}

/// 고정한 세션 카드의 진행 상황: 상태 · 단계, (총 단계가 있으면) 막대, 작업 내용
struct ProgressBlock: View {
    let progress: ProgressState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label).font(.caption.bold()).foregroundStyle(color)
                if let step = progress.step {
                    Text(progress.total_steps.map { "\(step)/\($0)" } ?? L("\(step)단계", "step \(step)"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                if let when = ago(progress.at) { Text(when).font(.caption2).foregroundStyle(.tertiary) }
            }
            if let total = progress.total_steps, total > 0 {
                let step = progress.state == "done" ? total : min(progress.step ?? 0, total)
                UsageBar(percent: Double(step) * 100 / Double(total), color: color)  // 창이 비활성이어도 색이 남는다
            }
            Text(progress.task).font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private var label: String {
        switch progress.state {
        case "done": return L("완료", "Done")
        case "stopped": return L("멈춤", "Stopped")
        default: return L("진행 중", "In progress")
        }
    }

    private var color: Color {
        switch progress.state {
        case "done": return .green
        case "stopped": return .orange
        default: return .blue
        }
    }
}

/// 에이전트 구역: 이름 옆에 아이콘(고정한 세션 먼저, 그다음 나머지 대기 요청), 아래에 사용량, 그 아래에 고른 것 하나의 카드.
struct AgentSection: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: KeyboardNav
    let agent: AgentState
    @State private var selectedID: String?
    @State private var hidden = Set<String>()
    @State private var shownAt = Date()  // 지금 카드가 뜬 시각 (↩ 승인은 0.5초 뒤부터)
    @State private var focusTick = 0
    private var keyFocused: Bool { nav.active && nav.focusedAgent == agent.id }

    private var entries: [ChipEntry] {
        let byAge = agent.pending.sorted { ($0.created ?? 0) < ($1.created ?? 0) }
        let ordered = byAge.filter { $0.kind == "permission" } + byAge.filter { $0.kind != "permission" }
        // 세션별로 묶는다 (세션 정보가 없는 이전 항목은 각자 하나)
        func key(_ item: PendingItem) -> String { item.session.flatMap { $0.isEmpty ? nil : $0 } ?? "id:" + item.id }
        var groups: [String: [PendingItem]] = [:]
        var order: [String] = []
        for item in ordered {
            if groups[key(item)] == nil { order.append(key(item)) }
            groups[key(item), default: []].append(item)
        }
        let pins = agent.pins ?? []
        let expired = agent.expired ?? []
        var result: [ChipEntry] = []
        var used = Set<String>()
        for pin in pins {
            if let group = groups[pin.session], let first = group.first {
                result.append(.request(first, pinned: true, waiting: group.count))
                used.insert(pin.session)
            } else if let late = expired.first(where: { $0.session == pin.session }) {
                result.append(.expired(late))
                used.insert(pin.session)
            } else {
                result.append(.idle(pin))
            }
        }
        for name in order where !used.contains(name) {
            let group = groups[name] ?? []
            if let first = group.first { result.append(.request(first, pinned: false, waiting: group.count)) }
        }
        for late in expired where !used.contains(late.session) && groups[late.session] == nil {
            result.append(.expired(late))
        }
        return result
    }

    /// 고른 것이 사라지면 맨 앞 대기(또는 시간 초과) 요청을 보여준다 (고정만 된 세션은 눌렀을 때만 보인다).
    /// ✕로 접은 카드는 아이콘을 다시 누를 때까지 보이지 않는다
    private var current: ChipEntry? {
        let all = entries.filter { !hidden.contains($0.contentKey) }
        if let chosen = all.first(where: { $0.id == selectedID }) { return chosen }
        return all.first { $0.needsAttention } ?? all.first { $0.hasProgress }
    }

    private func collapse(_ entry: ChipEntry) {
        hidden.insert(entry.contentKey)
        if selectedID == entry.id { selectedID = nil }
    }

    /// 아이콘을 눌렀을 때 (키보드 숫자도 같다)
    private func choose(_ entry: ChipEntry) {
        // 고정 세션 카드는 다시 누르면 닫는다. 접어 둔 카드는 누르면 다시 펼친다
        if hidden.remove(entry.contentKey) != nil { selectedID = entry.id }
        else if case .idle = entry, selectedID == entry.id { selectedID = nil } else { selectedID = entry.id }
    }

    private func report() {
        nav.chipCounts[agent.id] = entries.count
        nav.attention[agent.id] = current?.needsAttention ?? false
    }

    private func handle(_ key: KeyboardNav.Key) {
        switch key {
        case .select(let index):
            let list = entries
            guard index < list.count else { NSSound.beep(); return }
            choose(list[index])
        case .enter:
            switch current {
            case .request(let item, _, _)?:
                guard item.can_answer, !store.busy.contains(item.id) else { return }
                if item.actions.contains("allow") {
                    // 메뉴를 열자마자 습관처럼 누른 ↩로 읽지 않은 명령이 승인되지 않게
                    guard Date().timeIntervalSince(shownAt) >= 0.5 else { NSSound.beep(); return }
                    store.respond(item, "allow")
                } else if item.actions.contains("reply") {
                    focusTick += 1
                } else if !item.actions.contains("deny") {
                    store.respond(item, "click")  // 창에서 답하는 요청: 창 아이콘과 같다
                }
            case .expired(let item)?:
                openApp(item.target_bundle)
            case .idle(let pin)?:
                openApp(pin.target_bundle)  // 고정한 세션(진행 중 등): 그 창으로
            case nil:
                break
            }
        case .delete:
            switch current {
            case .request(let item, _, _)?:
                if item.can_answer && item.actions.contains("deny") && !store.busy.contains(item.id) { store.respond(item, "deny") }
            case .expired(let item)?:
                if item.pinned, let entry = current { collapse(entry) } else { store.clearExpired(agent: agent.id, session: item.session) }
            default:
                break
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(agent.label).font(.headline)
                let shown = current?.id
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            PendingChip(entry: entry, selected: entry.id == shown,
                                        number: keyFocused && index < 9 ? index + 1 : nil) { choose(entry) }
                        }
                        ForEach(agent.starting ?? []) { start in
                            Text("…")
                                .font(.caption.bold().monospaced())
                                .frame(width: 18, height: 18)
                                .background(Circle().stroke(Color.gray, style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                                .help(L("\(start.project) · 시작 중", "\(start.project) · starting"))
                        }
                    }
                    .padding(.vertical, 2).padding(.trailing, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)  // 남는 폭을 차지해 + 를 오른쪽 끝으로 민다
                if !agent.installed {
                    Text(L("훅 미설치", "Hooks not installed")).font(.caption2).foregroundStyle(.tertiary).fixedSize()
                }
                if agent.can_launch == true {
                    LaunchButton(agent: agent.id)
                }
            }
            ForEach(agent.usage, id: \.self) { UsageRowView(row: $0) }
            switch current {
            case .request(let item, _, let waiting)?:
                let entry = current!
                PendingCard(agent: agent.id, item: item, waiting: waiting, keepShown: { selectedID = entry.id },
                            collapse: { collapse(entry) }, autoFocus: keyFocused, focusTick: focusTick)
                    .id(item.id)
            case .expired(let item)?:
                let entry = current!
                ExpiredCard(agent: agent.id, item: item, collapse: { collapse(entry) })
                    .id(entry.contentKey)  // 바뀌면 입력 중이던 답장·펼침 상태를 비운다
            case .idle(let pin)?:
                let entry = current!
                // 진행 상황 카드는 기본으로 다시 뜨므로 ✕는 접어 둔다 (새 보고가 오면 다시 보인다)
                PinnedCard(agent: agent.id, pin: pin, close: { if entry.hasProgress { collapse(entry) } else { selectedID = nil } })
            case nil:
                EmptyView()
            }
        }
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(keyFocused ? 0.6 : 0), lineWidth: 1.5)
            .padding(.horizontal, -6))
        .onAppear { shownAt = Date(); report() }
        .onChange(of: entries.map(\.id)) { _ in report() }
        .onChange(of: current?.contentKey) { _ in shownAt = Date(); report() }
        .onReceive(nav.events) { event in if event.agent == agent.id { handle(event.key) } }
    }
}

/// 글자 설정 한 줄. Enter나 [저장]으로 저장한다
struct TextSettingRow: View {
    @EnvironmentObject var store: Store
    let title: String
    let key: String
    @State private var draft = ""
    @State private var loaded = false

    private var saved: String {
        if case .string(let value)? = store.settings[key] { return value }
        return ""
    }

    var body: some View {
        HStack {
            Text(title).font(.callout).frame(width: 90, alignment: .leading)
            TextField("", text: $draft)
                .textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced))
                .onSubmit(save)
            if loaded && draft != saved {
                Button(L("저장", "Save"), action: save).font(.caption)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { draft = saved; loaded = true }
        .onChange(of: saved) { value in draft = value }
    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty, draft != saved else { return }
        store.setSetting(key, .string(draft))
    }
}

/// 소수 설정 한 줄 (예: 2.0초). Enter나 [저장]으로 저장한다. 범위 밖이거나 숫자가 아니면 저장하지 않는다
struct NumberSettingRow: View {
    @EnvironmentObject var store: Store
    let title: String
    let key: String
    let unit: String
    let range: ClosedRange<Double>
    @State private var draft = ""
    @State private var loaded = false

    private var saved: String {
        String(format: "%.1f", store.settings[key]?.number ?? range.lowerBound)
    }

    private var parsed: Double? {
        guard let value = Double(draft.trimmingCharacters(in: .whitespaces)), range.contains(value) else { return nil }
        return value
    }

    var body: some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            TextField("", text: $draft)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 56)
                .onSubmit(save)
            Text(unit).font(.callout).foregroundStyle(.secondary)
            if loaded && draft != saved {
                Button(L("저장", "Save"), action: save).font(.caption).disabled(parsed == nil)
            }
        }
        .onAppear { draft = saved; loaded = true }
        .onChange(of: saved) { value in draft = value }
    }

    private func save() {
        guard let value = parsed else { return }
        store.setSetting(key, .double(value))
        draft = String(format: "%.1f", value)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var draggingAgent: String?

    private func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { if case .bool(let value)? = store.settings[key] { return value } else { return true } },
                set: { store.setSetting(key, .bool($0)) })
    }

    private var language: Binding<String> {
        Binding(get: { if case .string(let value)? = store.settings["language"] { return value } else { return "auto" } },
                set: { store.setSetting("language", .string($0)) })
    }

    private func minutes(_ key: String) -> Binding<Int> {
        number(key, fallback: 30)
    }

    private func number(_ key: String, fallback: Int) -> Binding<Int> {
        Binding(get: { if case .int(let value)? = store.settings[key] { return value } else { return fallback } },
                set: { store.setSetting(key, .int($0)) })
    }

    @ViewBuilder
    private func sizePicker(_ title: String, _ key: String, fallback: [Int], label: @escaping (Int) -> String) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Picker("", selection: number(key, fallback: fallback[0])) {
                ForEach(store.state?.settings?.choices?[key] ?? fallback, id: \.self) { Text(label($0)).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }

    private func switchRow(_ title: String, _ key: String) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Toggle("", isOn: flag(key)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }

    @ViewBuilder
    private func toggle(_ title: String, _ key: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            switchRow(title, key)
            Text(help).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func timeout(_ key: String) -> some View {
        HStack {
            Text(L("응답 기다리는 시간", "Wait for a response")).font(.callout)
            Spacer()
            Picker("", selection: minutes(key)) {
                ForEach(store.state?.settings?.timeout_choices ?? [5, 10, 15, 30], id: \.self) { Text(L("\($0)분", "\($0) min")).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.subheadline.bold()).foregroundStyle(.secondary).padding(.top, 10)
    }

    var body: some View {
        if let loaded = store.state?.settings, loaded.schema != supportedSettingsSchema {
            Text(L("설정 형식 v\(loaded.schema)를 모릅니다 — 앱을 다시 빌드하세요 (app/build.sh)",
                   "Unknown settings format v\(loaded.schema) — rebuild the app (app/build.sh)"))
                .font(.caption).foregroundStyle(.orange).padding(.vertical, 12)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                header(L("일반", "General"))
                HStack {
                    Text(L("언어", "Language")).font(.callout)
                    Spacer()
                    Picker("", selection: language) {
                        Text(L("시스템 설정", "System")).tag("auto")
                        Text("한국어").tag("ko")
                        Text("English").tag("en")
                    }
                    .labelsHidden().fixedSize()
                }

                sizePicker(L("창 너비", "Window width"), "app.width", fallback: [380, 460, 560]) { width in
                    switch width {
                    case ..<400: return L("좁게", "Narrow")
                    case ..<500: return L("보통", "Medium")
                    default: return L("넓게", "Wide")
                    }
                }
                sizePicker(L("최대 높이", "Maximum height"), "app.max_height", fallback: [480, 620, 800, 1000]) { "\($0) pt" }
                toggle(L("메뉴 키보드 조작", "Keyboard control in the menu"), "app.keyboard_nav",
                       L("⇥ 에이전트 이동, 1–9 세션 고르기(입력칸 안에서는 ⌘1–9), ↩ 승인·보내기, ⌫ 취소, esc 닫기.",
                         "⇥ next agent, 1–9 pick a session (⌘1–9 while typing), ↩ approve or send, ⌫ deny, esc close."))
                VStack(alignment: .leading, spacing: 1) {
                    HotKeyRow()
                    Text(store.hotKeyFailed
                         ? L("다른 앱이 이미 쓰는 단축키예요. 다른 조합을 골라 주세요.", "Another app already uses this shortcut. Pick another.")
                         : L("어디서든 이 키로 메뉴를 열고 닫아요. ⌘·⌥·⌃ 중 하나를 포함해야 해요.",
                             "Opens and closes the menu from anywhere. Include ⌘, ⌥ or ⌃."))
                        .font(.caption2).foregroundStyle(store.hotKeyFailed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    NumberSettingRow(title: L("터미널로 돌아왔다고 볼 시간", "Time back in the terminal"),
                                     key: "focus.return_delay_seconds", unit: L("초", "s"), range: 0...30)
                    Text(L("터미널이 이 시간 동안 계속 앞에 있어야 돌아온 것으로 봐요. 전체 화면을 넘기며 스쳐 가는 건 무시해요. 0이면 바로.",
                           "The terminal must stay in front this long to count as returning. Swiping past it is ignored. 0 means immediately."))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                header(L("승인 요청", "Permission requests"))
                timeout("permission.timeout_minutes")
                toggle(L("알림 배너 띄우기", "Show notification banner"), "permission.banner",
                       L("끄면 메뉴 막대 대기열에만 올라와요.", "When off, requests only appear in the menu bar list."))
                toggle(L("Claude 앱 세션도 알림 배너 띄우기", "Also show banners for Claude app sessions"), "permission.banner_in_agent_app",
                       L("Claude 데스크톱 앱이 같은 요청을 직접 알려요. 끄면 메뉴 막대 대기열에만 올라와요.",
                         "The Claude desktop app already notifies for these. When off, they only appear in the menu bar list."))

                header(L("작업 완료", "Task complete"))
                toggle(L("작업 완료 알리기", "Notify when a task completes"), "stop.enabled",
                       L("끄면 작업을 마쳐도 알림·메뉴에 올리지 않아요. + 버튼으로 연 세션의 첫 지시는 예외예요.",
                         "When off, finished tasks don't show up in notifications or the menu. The first prompt of a session opened with + still does."))
                toggle(L("알림·메뉴에서 바로 답장하기", "Reply from the notification or menu"), "stop.reply",
                       L("끄면 알림만 띄우고 기다리지 않아요. 에이전트를 붙잡지 않고, 답장은 터미널에서 해요.",
                         "When off, it only notifies and doesn't wait: the agent isn't held, and you reply in the terminal."))
                timeout("stop.timeout_minutes")
                toggle(L("알림 배너 띄우기", "Show notification banner"), "stop.banner",
                       L("끄면 메뉴 막대 대기열에만 올라와요.", "When off, requests only appear in the menu bar list."))
                toggle(L("터미널로 돌아가면 거두기", "Dismiss when returning to the terminal"), "stop.dismiss_on_return",
                       L("끄면 답장하거나 시간이 지날 때까지 메뉴에 남아요.", "When off, it stays in the menu until you reply or it times out."))
                toggle(L("터미널을 보고 있을 때도 메뉴에 올리기", "Queue even while viewing the terminal"), "stop.queue_when_focused",
                       L("켜면 보고 있는 동안엔 메뉴에만 올리고, 다른 앱으로 가면 알림을 띄워요.",
                         "When on, it goes to the menu while you're in the terminal and notifies once you switch apps."))

                header(L("키 입력", "Typing"))
                toggle(L("터미널에서 키를 누르면 거두기", "Dismiss when typing in the terminal"), "keyboard.dismiss_on_typing",
                       L("승인 요청·작업 완료를 기다리는 동안 그 세션의 터미널에서 키를 누르면 메뉴·알림에서 거두고 터미널에서 답하게 해요. 입력 모니터링 권한이 필요해요(어떤 키인지는 읽지 않아요). 같은 터미널 앱의 다른 창에서 눌러도 거둬요.",
                         "While a request waits, pressing a key in that session's terminal removes it from the menu and notifications so you answer in the terminal. Needs Input Monitoring permission (which keys are pressed is not read). Typing in another window of the same terminal app also dismisses it."))
                if store.settings["keyboard.dismiss_on_typing"] == .bool(true) && !KeyboardWatcher.granted {
                    HStack {
                        Text(L("입력 모니터링 권한이 없어요", "Input Monitoring is not allowed"))
                            .font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button(L("시스템 설정 열기", "Open System Settings")) { KeyboardWatcher.openSettings() }
                            .controlSize(.small)
                    }
                }

                header(L("업데이트", "Updates"))
                toggle(L("새 버전 확인", "Check for new versions"), "app.update_check",
                       L("6시간마다 GitHub(공개 저장소)에서 최신 릴리즈를 확인해요(네트워크, 계정 정보는 보내지 않아요). 새 버전이 있으면 새로고침 버튼 옆에 아이콘이 떠요.",
                         "Checks the latest release on GitHub (public repository) every 6 hours (network, no account info sent). When a new version is out, an icon appears next to the refresh button."))

                header(L("사용량", "Usage"))
                toggle(L("Copilot 한도를 GitHub에서 가져오기", "Fetch Copilot limits from GitHub"), "usage.copilot_github",
                       L("gh(GitHub CLI)에 로그인된 github.com 계정으로 10분마다 GitHub에 요청해요(네트워크). 끄면 이번 달 사용 횟수만 보여요.",
                         "Asks GitHub every 10 minutes with the github.com account logged in to gh (GitHub CLI). Turn off to stay offline and show only this month's count."))

                toggle(L("Kiro 한도를 kiro-cli로 가져오기", "Fetch Kiro limits with kiro-cli"), "usage.kiro_cli",
                       L("메뉴를 열 때 10분마다 kiro-cli로 /usage를 실행해요(kiro-cli가 로그인된 계정으로 네트워크 요청). 끄면 세션 기록의 이번 달 크레딧 합계만 보여요.",
                         "Runs /usage with kiro-cli every 10 minutes while the menu is open (network, using kiro-cli's login). Turn off to show only this month's total from session logs."))

                toggle(L("Antigravity 한도를 agy로 가져오기", "Fetch Antigravity limits with agy"), "usage.antigravity_cli",
                       L("메뉴를 열 때 10분마다 agy로 /usage를 실행해요(agy가 로그인된 계정으로 네트워크 요청, 약 10초). 끄면 Antigravity 사용량은 표시하지 않아요.",
                         "Runs /usage with agy every 10 minutes while the menu is open (network, using agy's sign-in, about 10 s). Turn off to hide Antigravity usage."))

                header(L("새 세션 (+)", "New session (+)"))
                TextSettingRow(title: L("터미널 명령", "Terminal command"), key: "launch.terminal")
                Text(L("{script}: 폴더로 이동해 에이전트를 실행하는 스크립트. {folder} {agent} {command}도 쓸 수 있어요. 기본값은 macOS 터미널.",
                       "{script}: a script that cd's into the folder and runs the agent. {folder} {agent} {command} also work."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextSettingRow(title: "Claude", key: "launch.claude.command")
                TextSettingRow(title: "Codex", key: "launch.codex.command")
                TextSettingRow(title: "Copilot", key: "launch.copilot.command")
                TextSettingRow(title: "Kiro", key: "launch.kiro.command")

                header(L("에이전트", "Agents"))
                ForEach(menuAgents, id: \.0) { id, label in
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary)
                        switchRow(label, "agents.\(id).enabled")
                    }
                    .contentShape(Rectangle())
                    .onDrag {
                        draggingAgent = id
                        return NSItemProvider(object: id as NSString)
                    }
                    .onDrop(of: [.plainText], delegate: AgentDropDelegate(target: id, dragging: $draggingAgent,
                                                                           order: menuAgents.map(\.0), save: saveAgentOrder))
                }
                Text(L("끈 에이전트는 MacAgency가 관여하지 않고 에이전트 자체 프롬프트가 떠요. ≡를 끌어 메뉴 순서를 바꿀 수 있어요.",
                       "MacAgency stays out of disabled agents; their own prompts appear instead. Drag ≡ to reorder the menu."))
                    .font(.caption2).foregroundStyle(.secondary)

                HStack {
                    Text(L("다음 요청부터 적용돼요.", "Applies from the next request.")).font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    Button(L("기본값으로", "Reset to defaults")) { store.resetSettings() }.font(.caption)
                }
                .padding(.top, 8)

                Divider().padding(.vertical, 4)
                HStack {
                    Text(L("문제가 있나요?", "Something wrong?")).font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("로그 파일 열기", "Open log file")) { revealLogFile() }.font(.caption)
                        .help(L("Finder에서 hook.log를 보여 줘요", "Shows hook.log in Finder"))
                    Button(L("버그 리포트", "Report a bug")) {
                        if let url = BugReport.url(coreContext) { NSWorkspace.shared.open(url) }
                    }
                    .font(.caption)
                    .help(L("GitHub 새 이슈 화면을 버전 정보를 채워 열어요. 로그는 넣지 않아요. 직접 제출해야 올라가요.",
                            "Opens a new GitHub issue with version info filled in (no log). Nothing is sent until you submit."))
                }
                HStack {
                    Text(L("끄면 알림·승인 요청을 받지 않아요. 에이전트는 자체 프롬프트로 물어요.", "While quit, MacAgency stays out of the way: agents ask in their own prompts."))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("MacAgency 종료", "Quit MacAgency")) { NSApplication.shared.terminate(nil) }.font(.caption)
                }
                .padding(.bottom, BundleSetup.isBundled ? 0 : 10)
                if BundleSetup.isBundled {  // 내려받은 앱: 설치한 것을 앱에서 지운다
                    HStack {
                        Spacer()
                        Button(L("MacAgency 제거…", "Uninstall MacAgency…")) { BundleSetup.offerUninstall() }.font(.caption)
                    }
                    .padding(.bottom, 10)
                }
            }
        }
    }

    /// 설정의 순서(agents.order) 그대로. 빠진 에이전트는 코어가 정한 기본 순서로 뒤에 붙는다
    private var menuAgents: [(String, String)] {
        let labels = ["claude": "Claude", "codex": "Codex", "copilot": "Copilot", "antigravity": "Antigravity", "kiro": "Kiro"]
        var values = JSONObject()
        if case .string(let text)? = store.settings["agents.order"] { values["agents.order"] = .string(text) }
        return UserSettings.agentOrder(values)
            .filter { store.settings["agents.\($0).enabled"] != nil }
            .map { ($0, labels[$0] ?? $0) }
    }

    private func saveAgentOrder(_ order: [String]) {
        store.setSetting("agents.order", .string(order.joined(separator: ",")))
    }
}

/// 메뉴 열기 단축키 입력: 누르면 다음 키 조합을 기록한다 (Esc 취소, ⌫ 지우기). 앱 안의 키만 보므로 권한이 필요 없다
struct HotKeyRow: View {
    @EnvironmentObject var store: Store
    @State private var recording = false
    @State private var monitor: Any?

    private var value: String { if case .string(let text)? = store.settings["app.hotkey"] { return text } else { return "" } }

    var body: some View {
        HStack {
            Text(L("메뉴 열기 단축키", "Shortcut to open the menu")).font(.callout)
            Spacer()
            Button(recording ? L("키를 누르세요…", "Press keys…")
                   : (value.isEmpty ? L("없음", "None") : MenuHotKey.display(value))) {
                recording ? stop() : start()
            }
            .font(.callout.monospaced())
            if !value.isEmpty && !recording {
                Button { store.setSetting("app.hotkey", .string("")) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(L("단축키 지우기", "Clear shortcut"))
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        store.hotKey.suspended = true  // 기록 중엔 지금 단축키가 메뉴를 닫지 않게
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 53: stop()  // Esc
            case 51, 117:  // ⌫, ⌦
                store.setSetting("app.hotkey", .string(""))
                stop()
            default:
                guard let text = MenuHotKey.encode(event) else { NSSound.beep(); return nil }
                store.setSetting("app.hotkey", .string(text))
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        store.hotKey.suspended = false
        store.updateHotKey()
    }
}

/// 설정의 에이전트 줄 끌어 놓기: 다른 줄 위로 들어가면 바로 그 자리로 옮겨 저장한다
/// (놓지 않고 취소해도 마지막으로 지나간 자리가 남는다. 순서만 바꾸므로 되돌리기 쉽다)
struct AgentDropDelegate: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let order: [String]
    let save: ([String]) -> Void

    func dropEntered(info: DropInfo) {
        guard let moving = dragging, moving != target,
              let from = order.firstIndex(of: moving), let to = order.firstIndex(of: target) else { return }
        var list = order
        list.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        save(list)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// 스크롤 안 내용의 실제 높이 (메뉴 창 높이를 정하는 데 쓴다)
struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @StateObject private var nav = KeyboardNav()
    @State var showSettings = false
    @State private var contentHeight: CGFloat?
    private var maxHeight: CGFloat { CGFloat(store.intSetting("app.max_height", 620)) }

    private func updateNav() {
        nav.active = !showSettings && store.settings["app.keyboard_nav"] != .bool(false)
        if nav.active && nav.focusedAgent == nil { nav.resetFocus() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(nsImage: appIconImage).resizable().frame(width: 22, height: 22)
                Text("MacAgency").font(.title3.bold())
                Spacer()
                if let update = store.state?.update, let url = URL(string: update.url) {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                    }
                    .buttonStyle(.borderless)
                    .help(L("새 버전 \(update.version)이 있어요. 누르면 릴리즈 페이지를 열어요.",
                            "Version \(update.version) is available. Click to open the release page."))
                }
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help(L("새로고침", "Refresh"))
                if store.state?.settings != nil {
                    Button { showSettings.toggle() } label: { Image(systemName: showSettings ? "gearshape.fill" : "gearshape") }
                        .buttonStyle(.borderless).help(showSettings ? L("목록으로", "Back to list") : L("설정", "Settings"))
                }
            }
            .padding([.horizontal, .top], 12).padding(.bottom, 6)
            if let error = store.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red).padding(.horizontal, 12).padding(.bottom, 6)
            }
            ForEach(store.state?.warnings ?? [], id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 12).padding(.bottom, 4)
            }
            ForEach(store.state?.dismissable_warnings ?? [], id: \.self) { warning in
                HStack(alignment: .firstTextBaseline) {
                    Label(warning.text, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button { store.clearWarning(warning) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless).help(warning.key.hasPrefix("update:")
                          ? L("이상 없으면 지우기 (다시 업데이트되면 또 알려요)", "Dismiss if it works fine (shown again on the next update)")
                          : L("경고 지우기 (로그 파일은 그대로)", "Clear warning (the log file is kept)"))
                }
                .padding(.horizontal, 12).padding(.bottom, 4)
            }
            Divider()
            ScrollView {
                Group {
                if showSettings {
                    SettingsView().padding(.horizontal, 12)
                } else {
                VStack(alignment: .leading, spacing: 0) {
                    let agents = store.state?.agents ?? []
                    if agents.isEmpty {
                        Text(store.state == nil ? L("불러오는 중…", "Loading…") : L("설치된 에이전트가 없어요", "No agents installed"))
                            .foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                    ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                        if index > 0 { Divider() }
                        AgentSection(agent: agent)
                    }
                    if nav.active && !agents.isEmpty {
                        Text(L("⇥ 에이전트 · 1–9 세션 · ↩ 승인·보내기 · ⌫ 취소 · esc 닫기",
                               "⇥ agent · 1–9 session · ↩ approve/send · ⌫ deny · esc close"))
                            .font(.caption2).foregroundStyle(.tertiary).padding(.vertical, 6)
                    }
                }
                .padding(.horizontal, 12)
                }
                }
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                })
            }
            // 메뉴 막대 창은 ScrollView의 maxHeight를 따르지 않고 내용에 맞춰 커지기도 해서, 높이를 직접 정한다:
            // 내용 높이와 최대 높이 중 작은 값. 처음 재기 전에는 최대 높이.
            .frame(height: min(contentHeight ?? maxHeight, maxHeight))
            .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        }
        .frame(width: CGFloat(store.intSetting("app.width", 380)))
        .onChange(of: showSettings) { _ in contentHeight = nil; updateNav() }  // 화면이 바뀌면 다시 잰다
        .onChange(of: store.settings["app.keyboard_nav"]) { _ in updateNav() }
        .onChange(of: (store.state?.agents ?? []).map(\.id)) { ids in nav.agentOrder = ids }
        .environmentObject(nav)
        .background(WindowReader { nav.window = $0 })
        .onAppear {
            store.menuOpened()
            nav.agentOrder = (store.state?.agents ?? []).map(\.id)
            updateNav()
            nav.start()
            DispatchQueue.main.async { nav.resetFocus() }  // 구역들이 아이콘 수를 알린 뒤
        }
        .onDisappear {
            store.menuClosed()
            nav.stop()
        }
    }
}

struct MenuLabel: View {
    @ObservedObject var store: Store

    var body: some View {
        // 로봇 + 대기 건수, 경고가 있으면 ⚠ 를 덧붙인다
        HStack(spacing: 2) {
            Image(nsImage: menuBarRobot)
            if store.pendingCount > 0 {
                Text("\(store.pendingCount)")
            } else if store.hasWarnings {
                Image(systemName: "exclamationmark.triangle.fill")
            }
        }
    }
}

// MARK: - 로봇 아이콘 (앱 아이콘과 메뉴 막대 아이콘)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// 웃는 눈(∩)의 선 모양. 위쪽 반원
func eyePath(center: CGPoint, radius: CGFloat, width: CGFloat) -> CGPath {
    let arc = CGMutablePath()
    arc.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi, clockwise: false)
    return arc.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
}

/// 앱 아이콘: 배경 없이 흰 헬멧, 검은 화면, 빛나는 줄무늬 눈
func drawRobotIcon(_ ctx: CGContext, size s: CGFloat) {
    let space = CGColorSpaceCreateDeviceRGB()
    let center = CGPoint(x: s / 2, y: s / 2)

    // 배경 없이 로봇만, 아이콘 칸을 거의 채우도록 키운다 (그림은 0.57 폭 기준으로 그려져 있다)
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: 1.3, y: 1.3)  // 귀가 잘리지 않는 만큼
    ctx.translateBy(x: -center.x, y: -center.y + s * 0.02)

    // 헬멧: 귀(양옆) → 머리 → 화면
    let head = CGRect(x: s * 0.215, y: s * 0.25, width: s * 0.57, height: s * 0.46)
    let headPath = CGPath(roundedRect: head, cornerWidth: s * 0.17, cornerHeight: s * 0.17, transform: nil)
    let shell = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF), rgb(0xDDE3EA), rgb(0xA9B4C0)] as CFArray,
                           locations: [0, 0.6, 1])!
    for x in [head.minX - s * 0.045, head.maxX - s * 0.025] {
        let ear = CGRect(x: x, y: head.midY - s * 0.11, width: s * 0.07, height: s * 0.22)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: ear, cornerWidth: s * 0.03, cornerHeight: s * 0.03, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(shell, start: CGPoint(x: 0, y: ear.maxY), end: CGPoint(x: 0, y: ear.minY), options: [])
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0x000000, 0.55))
    ctx.addPath(headPath)
    ctx.setFillColor(rgb(0xE8EDF2))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(headPath)
    ctx.clip()
    ctx.drawLinearGradient(shell, start: CGPoint(x: 0, y: head.maxY), end: CGPoint(x: 0, y: head.minY), options: [])
    ctx.restoreGState()

    let visor = head.insetBy(dx: s * 0.05, dy: s * 0.055)
    let visorPath = CGPath(roundedRect: visor, cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil)
    ctx.saveGState()
    ctx.addPath(visorPath)
    ctx.clip()
    let glass = CGGradient(colorsSpace: space, colors: [rgb(0x26303C), rgb(0x0A0E13), rgb(0x020304)] as CFArray,
                           locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(glass, start: CGPoint(x: 0, y: visor.maxY), end: CGPoint(x: 0, y: visor.minY), options: [])
    // 화면 왼쪽 위 반사광
    ctx.setFillColor(rgb(0xFFFFFF, 0.07))
    ctx.fillEllipse(in: CGRect(x: visor.minX - s * 0.05, y: visor.midY, width: visor.width * 0.6, height: visor.height * 0.8))

    // 눈: 빛번짐 → 줄무늬 → 다시 빛번짐
    let eyeY = visor.midY - s * 0.025
    let eyes = [CGPoint(x: visor.midX - s * 0.105, y: eyeY), CGPoint(x: visor.midX + s * 0.105, y: eyeY)]
        .map { eyePath(center: $0, radius: s * 0.062, width: s * 0.04) }
    for eye in eyes {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: s * 0.045, color: rgb(0x3FD2FF, 1))
        ctx.addPath(eye)
        ctx.setFillColor(rgb(0x7FE6FF))
        ctx.fillPath()
        ctx.restoreGState()
        // 가로 줄무늬 (스캔라인)
        ctx.saveGState()
        ctx.addPath(eye)
        ctx.clip()
        ctx.setFillColor(rgb(0x0A0E13, 0.75))
        var y = eyeY - s * 0.02
        while y < eyeY + s * 0.08 {
            ctx.fill(CGRect(x: visor.minX, y: y, width: visor.width, height: s * 0.0045))
            y += s * 0.012
        }
        ctx.restoreGState()
    }
    ctx.restoreGState()
    ctx.restoreGState()  // 확대
}

/// 메뉴 막대 아이콘: 같은 로봇을 한 색(템플릿) 선으로. 얼굴(화면)은 채우지 않고 웃는 눈만 그린다
func robotTemplateImage(size: CGFloat = 22) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let u = size / 22
        ctx.setFillColor(.black)
        ctx.setStrokeColor(.black)
        // 귀
        for x in [0.6 * u, 19.2 * u] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: 7.6 * u, width: 2.2 * u, height: 6.4 * u),
                               cornerWidth: 1 * u, cornerHeight: 1 * u, transform: nil))
        }
        ctx.fillPath()
        // 머리 테두리 (안은 비운다)
        ctx.setLineWidth(1.8 * u)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 3.4 * u, y: 3.4 * u, width: 15.2 * u, height: 14.4 * u),
                           cornerWidth: 5 * u, cornerHeight: 5 * u, transform: nil))
        ctx.strokePath()
        // 웃는 눈
        for x in [8.2 * u, 13.8 * u] {
            ctx.addPath(eyePath(center: CGPoint(x: x, y: 9.4 * u), radius: 2.2 * u, width: 1.7 * u))
        }
        ctx.fillPath()
        return true
    }
    image.isTemplate = true  // 메뉴 막대의 밝은·어두운 모양에 맞춰 색이 바뀐다
    return image
}

let menuBarRobot = robotTemplateImage()

/// 메뉴 머리의 앱 아이콘 (앱 아이콘과 같은 그림)
let appIconImage: NSImage = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { _ in
    guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
    drawRobotIcon(ctx, size: 64)
    return true
}

/// --icon <폴더.iconset>: 앱 아이콘(로봇)을 iconset 크기별 PNG로 저장하고 끝낸다 (app/build.sh가 icns로 묶는다)
func makeIconIfRequested() {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: "--icon"), index + 1 < args.count else { return }
    let folder = URL(fileURLWithPath: args[index + 1])
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let size = base * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            drawRobotIcon(context.cgContext, size: CGFloat(size))
            context.flushGraphics()
            let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
    }
    // 메뉴 막대 아이콘 확인용
    if let tiff = robotTemplateImage(size: 88).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.deletingLastPathComponent().appendingPathComponent("menubar.png"))
    }
    exit(0)
}

/// --snapshot <png>: 메뉴 내용을 그림으로 저장하고 끝낸다 (화면 확인용). --settings: 설정 화면.
@MainActor
func snapshotIfRequested(_ store: Store) {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return }
    let path = args[index + 1]
    Task { @MainActor in
        await store.refresh()
        // 실제 창에 띄워 AppKit이 그린 그대로 저장한다 (ImageRenderer는 스크롤·버튼을 그리지 못한다)
        let host = NSHostingView(rootView: ContentView(showSettings: args.contains("--settings")).environmentObject(store)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))  // 화면 밖
        window.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        exit(0)
    }
}

struct MacAgencyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()

    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        makeIconIfRequested()
        snapshotIfRequested(store)
    }

    var body: some Scene {
        MenuBarExtra {
            ContentView().environmentObject(store)
        } label: {
            MenuLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
