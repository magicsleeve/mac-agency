import AppKit
import Combine
import MacAgencyCore
import SwiftUI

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
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // 기다리는 훅이 lsappinfo 없이 맨 앞 앱을 안다. 번들 id가 없는 앱이면 nil: 이전 앱이 계속 맨 앞인 것으로 남지 않게
            appHub?.setFrontmost(app.bundleIdentifier)
            guard let bundle = app.bundleIdentifier else { return }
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

    func setAppMode(_ id: String, _ kind: String, _ mode: String) {
        Task {
            let ok = await core { try Apps.set(id, kind, mode, coreContext) }
            if !ok { error = L("설정을 저장하지 못했습니다", "Couldn't save the setting") }
            await refresh()
        }
    }

    func forgetApp(_ id: String) {
        Task {
            _ = await core { try Apps.forget(id, coreContext) }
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
