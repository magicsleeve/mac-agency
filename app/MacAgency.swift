// macAgency 메뉴 막대 앱.
//
// 화면만 그린다. 무엇을 보여줄지는 `bin/macagency menu-state`(Python)가 JSON으로 정하고,
// 버튼은 `bin/macagency-respond`를 실행한다. 키체인·네트워크에 접근하지 않는다.
// 대기열 폴더가 바뀌면 즉시, 메뉴가 열려 있는 동안엔 30초마다 다시 읽는다.
import AppKit
import SwiftUI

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

/// 화면 언어. Python(menu-state의 "language")이 설정·시스템 언어로 정한 값을 따른다. 읽기 전엔 시스템 언어.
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
    var id: String { "pin:" + session }
}

// MARK: - 실행 도우미

enum Paths {
    static let root: String = {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "MacAgencyRoot") as? String { return configured }
        if let runtime = BundleSetup.runtime { return runtime }  // 내려받은 앱: 앱 안의 Python 코드
        return FileManager.default.currentDirectoryPath
    }()
    // Python 쪽(macagency/paths.py)과 같은 환경변수를 따른다 (테스트용)
    static let env = ProcessInfo.processInfo.environment
    static let stateHome = env["MACAGENCY_HOME"] ?? NSHomeDirectory() + "/Library/Application Support/macagency"
    static let pending = env["MACAGENCY_STATE_DIR"] ?? stateHome + "/pending"
    static let usage = stateHome + "/usage"
}

// MARK: - 내려받은 앱의 설치·제거

/// app/package.sh로 만든 앱은 Python 코드(install.py, bin/, macagency/)와 알림 앱을 Contents/Resources/runtime에 담고 있다.
/// 처음 열면 ~/Applications로 자기를 복사하고 훅·자동 실행을 설치한다(install.py bundle). 저장소에서 빌드한 앱은 해당 없음.
enum BundleSetup {
    static let runtime: String? = {
        guard Bundle.main.object(forInfoDictionaryKey: "MacAgencyRoot") == nil,
              let resources = Bundle.main.resourcePath else { return nil }
        let path = resources + "/runtime"
        return FileManager.default.fileExists(atPath: path + "/install.py") ? path : nil
    }()
    static var isBundled: Bool { runtime != nil }
    static let installedPath = NSHomeDirectory() + "/Applications/MacAgency.app"
    static let launchAgent = NSHomeDirectory() + "/Library/LaunchAgents/com.emuggie.macagency.menubar.plist"

    /// 내려받은 자리(다운로드 폴더, 앱 이동 보호로 옮겨진 임시 경로 포함)에서 열었거나, 아직 자동 실행이 설치되지 않았다
    static var needsSetup: Bool {
        guard isBundled else { return false }
        let here = URL(fileURLWithPath: Bundle.main.bundlePath).resolvingSymlinksInPath().path
        let installed = URL(fileURLWithPath: installedPath).resolvingSymlinksInPath().path
        return here != installed || !FileManager.default.fileExists(atPath: launchAgent)
    }

    static func run(_ executable: String, _ args: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func installer(_ args: [String]) -> (Int32, String) {
        run("/usr/bin/python3", [(runtime ?? "") + "/install.py"] + args)
    }

    /// /usr/bin/python3는 Command Line Tools가 있어야 동작한다 (없으면 설치 창만 뜬다)
    static func developerToolsReady() -> Bool {
        run("/usr/bin/xcode-select", ["-p"]).0 == 0
    }

    @MainActor static func offerSetup() {
        guard needsSetup else { return }
        NSApp.activate(ignoringOtherApps: true)
        guard developerToolsReady() else {
            let alert = NSAlert()
            alert.messageText = L("Command Line Tools가 필요해요", "Command Line Tools required")
            alert.informativeText = L("MacAgency는 macOS 기본 python3로 동작해요. 설치 창을 띄울게요. [설치]를 누르고, 끝나면 MacAgency를 다시 여세요.",
                                      "MacAgency runs on the macOS python3. An installer will open: click Install, then open MacAgency again when it finishes.")
            alert.addButton(withTitle: L("확인", "OK"))
            alert.runModal()
            _ = run("/usr/bin/xcode-select", ["--install"])
            exit(1)
        }
        let updating = FileManager.default.fileExists(atPath: launchAgent)
        let alert = NSAlert()
        alert.messageText = updating ? L("MacAgency 업데이트", "Update MacAgency") : L("MacAgency 설치", "Install MacAgency")
        alert.informativeText = L("""
            • 앱을 ~/Applications에 복사해요.
            • 설치된 에이전트(Claude Code, Codex, Copilot, Antigravity)에 훅을 등록해요. 바뀌는 설정 파일은 백업해요.
            • 로그인하면 메뉴 막대 앱이 자동으로 켜져요.
            """, """
            • Copies the app to ~/Applications.
            • Adds hooks to the agents you have (Claude Code, Codex, Copilot, Antigravity). Changed config files are backed up.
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
        let args = ["bundle"] + (statusLine.state == .on ? ["--statusline"] : [])
        runWithProgress(L("설치하는 중…", "Installing…"), args) { status, output in
            let done = NSAlert()
            done.messageText = status == 0 ? L("설치했어요", "Installed") : L("설치하지 못했어요", "Installation failed")
            done.informativeText = status == 0
                ? L("메뉴 막대의 로봇 아이콘을 눌러 보세요. 첫 알림이 뜨면 허용하고, 시스템 설정 → 알림 → AgentNotifier에서 스타일을 '알림'으로 바꾸세요. 이미 실행 중인 에이전트 세션은 다시 시작해야 적용돼요.",
                    "Click the robot in the menu bar. Allow notifications when the first one appears, and set System Settings → Notifications → AgentNotifier to Alerts. Restart agent sessions that are already running.")
                : L("아래 내용을 확인하세요.", "See the details below.")
            done.accessoryView = outputView(output)
            done.runModal()
            exit(status == 0 ? 0 : 1)  // 설치된 앱은 자동 실행(launchd)으로 이미 떠 있다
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
        runWithProgress(L("제거하는 중…", "Uninstalling…"), ["bundle-uninstall"]) { status, output in
            let done = NSAlert()
            done.messageText = status == 0 ? L("제거했어요", "Uninstalled") : L("일부를 제거하지 못했어요", "Some parts were not removed")
            done.accessoryView = outputView(output)
            done.runModal()
            exit(0)
        }
    }

    @MainActor private static func runWithProgress(_ title: String, _ args: [String],
                                                   then: @escaping @MainActor (Int32, String) -> Void) {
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
            let (status, output) = installer(args)
            await MainActor.run {
                panel.close()
                then(status, output)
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
}

func runPython(_ script: String, _ args: [String]) async -> (Int32, Data) {
    await Task.detached {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [Paths.root + "/bin/" + script] + args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, Data()) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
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
    private var timer: Timer?
    private var scheduled = false

    init() {
        watchers = [
            DirectoryWatcher(path: Paths.pending) { [weak self] in self?.scheduleRefresh() },
            DirectoryWatcher(path: Paths.usage) { [weak self] in self?.scheduleRefresh() },
        ]
        scheduleRefresh()
    }

    var pendingCount: Int { state?.pending_count ?? 0 }
    var hasWarnings: Bool {
        !(state?.warnings.isEmpty ?? true) || !(state?.dismissable_warnings?.isEmpty ?? true) || error != nil
    }

    func clearWarning(_ warning: DismissableWarning) {
        Task {
            _ = await runPython("macagency", ["warnings", "clear", warning.key, warning.value])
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
        let (status, data) = await runPython("macagency", ["menu-state"])
        guard status == 0 else {
            error = L("상태를 읽지 못했습니다 (macagency menu-state 종료 코드 \(status))",
                      "Couldn't read state (macagency menu-state exit code \(status))")
            return
        }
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
            let (status, _) = await runPython("macagency", ["launch", agent, folder])
            if status != 0 { error = L("새 세션을 열지 못했습니다 — 설정의 시작 명령을 확인하세요", "Couldn't start a session — check the launch command in Settings") }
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
            let (status, _) = await runPython("macagency", ["pin", "expired", agent, session])
            if status != 0 { error = L("고정하지 못했습니다", "Couldn't pin") }
            await refresh()
        }
    }

    func clearExpired(agent: String, session: String) {
        Task {
            _ = await runPython("macagency", ["expired", "clear", agent, session])
            await refresh()
        }
    }

    func pin(_ item: PendingItem) {
        Task {
            let (status, _) = await runPython("macagency", ["pin", "add", item.id])
            if status != 0 { error = L("고정하지 못했습니다", "Couldn't pin") }
            await refresh()
        }
    }

    func unpin(agent: String, session: String) {
        Task {
            _ = await runPython("macagency", ["pin", "remove", agent, session])
            await refresh()
        }
    }

    func setSetting(_ key: String, _ value: SettingValue) {
        settings[key] = value  // 바로 화면에 반영하고, 저장 결과는 새로고침으로 맞춘다
        Task {
            let (status, _) = await runPython("macagency", ["settings", "set", key, value.arg])
            if status != 0 { error = L("설정을 저장하지 못했습니다", "Couldn't save the setting") + " (\(key))" }
            await refresh()
        }
    }

    func resetSettings() {
        Task {
            _ = await runPython("macagency", ["settings", "reset"])
            await refresh()
        }
    }

    func respond(_ item: PendingItem, _ action: String, text: String? = nil) {
        busy.insert(item.id)
        var args = [item.id, action]
        if let text = text { args += ["--text", text] }
        Task {
            let (status, _) = await runPython("macagency-respond", args)
            if status != 0 { error = L("응답하지 못했습니다 — 이미 처리된 요청일 수 있어요", "Couldn't respond — the request may already be handled") }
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

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(barColor(percent))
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
    @State private var reply = ""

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
                // ✕ (항상 보인다). 고정한 세션: 카드만 접는다(훅은 계속 기다려서 다시 펼쳐 답할 수 있다).
                // 고정하지 않은 세션: 결정·답장 없이 훅을 끝낸다. 승인 요청은 터미널 프롬프트로 넘어가고, 작업 완료는 그대로 멈춘다
                let pinned = item.pinned ?? false
                Button { if pinned { collapse() } else { store.respond(item, "dismiss") } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(pinned ? L("카드 접기 (다시 펼쳐 답할 수 있어요)", "Collapse (open it again to answer)")
                      : item.kind == "permission" ? L("닫기 — 터미널에서 답해요", "Dismiss — answer in the terminal") : L("닫기", "Dismiss"))
                .disabled(busy || (!pinned && !item.can_answer))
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
                CardBody(summary: item.body, detail: item.detail)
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
    }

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
struct CardBody: View {
    let summary: String
    let detail: String?
    @State private var expanded = false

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
            Text(expanded ? full : summary)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(expanded ? nil : 3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasMore {
                HStack(spacing: 2) {
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    Text(expanded ? L("접기", "Less") : L("펼치기", "More"))
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
        .onTapGesture { if hasMore { expanded.toggle() } }
        .help(hasMore ? (expanded ? L("눌러서 접기", "Click to collapse") : L("눌러서 전체 보기", "Click to see everything")) : "")
    }
}

/// 응답 시간이 지난 요청: 내용은 그대로 보여 주되 입력은 막고, 창으로 이동해 답하도록 빨간색으로 안내한다
struct ExpiredCard: View {
    @EnvironmentObject var store: Store
    let agent: String
    let item: ExpiredItem
    var collapse: () -> Void = {}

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
                CardBody(summary: item.body, detail: item.detail)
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
            Label(L("응답 시간이 지났어요 — 창으로 이동해서 답하세요", "Response time ran out — open the window to answer"),
                  systemImage: "clock.badge.exclamationmark")
                .font(.caption.bold()).foregroundStyle(.red)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.5), lineWidth: 1))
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
        case .idle(let pin): return pin.id
        }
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
    let select: () -> Void

    var body: some View {
        let (symbol, color, pinned, help): (String, Color, Bool, String) = {
            switch entry {
            case .request(let item, let pinned, _):
                let approval = item.kind == "permission"
                let title = item.title.isEmpty ? (approval ? L("승인 요청", "Permission request") : L("작업 완료", "Task complete")) : item.title
                return (approval ? "?" : "!", approval ? .orange : .blue, pinned, item.project.isEmpty ? title : "\(title) · \(item.project)")
            case .expired(let item):
                let suffix = L(" · 응답 시간 초과", " · response time ran out")
                return (item.kind == "permission" ? "?" : "!", .red, item.pinned, (item.project.isEmpty ? item.title : "\(item.title) · \(item.project)") + suffix)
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
            Text(pin.status == "stop"
                 ? L("작업을 마치고 다음 지시를 기다려요. 창으로 이동해서 입력하세요.", "Finished and waiting for your next message. Open the window to type it.")
                 : pin.status == "permission"
                 ? L("터미널에서 승인을 기다려요.", "Waiting for approval in the terminal.")
                 : L("진행 중이에요.", "Working."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}

/// 에이전트 구역: 이름 옆에 아이콘(고정한 세션 먼저, 그다음 나머지 대기 요청), 아래에 사용량, 그 아래에 고른 것 하나의 카드.
struct AgentSection: View {
    let agent: AgentState
    @State private var selectedID: String?
    @State private var hidden = Set<String>()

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
        return all.first { $0.needsAttention }
    }

    private func collapse(_ entry: ChipEntry) {
        hidden.insert(entry.contentKey)
        if selectedID == entry.id { selectedID = nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(agent.label).font(.headline)
                let shown = current?.id
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(entries) { entry in
                            PendingChip(entry: entry, selected: entry.id == shown) {
                                // 고정 세션 카드는 다시 누르면 닫는다. 접어 둔 카드는 누르면 다시 펼친다
                                if hidden.remove(entry.contentKey) != nil { selectedID = entry.id }
                                else if case .idle = entry, selectedID == entry.id { selectedID = nil } else { selectedID = entry.id }
                            }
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
                            collapse: { collapse(entry) })
                    .id(item.id)
            case .expired(let item)?:
                let entry = current!
                ExpiredCard(agent: agent.id, item: item, collapse: { collapse(entry) })
                    .id(entry.contentKey)  // 바뀌면 입력 중이던 답장·펼침 상태를 비운다
            case .idle(let pin)?:
                PinnedCard(agent: agent.id, pin: pin, close: { selectedID = nil })
            case nil:
                EmptyView()
            }
        }
        .padding(.vertical, 6)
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

                header(L("작업 완료", "Task complete"))
                timeout("stop.timeout_minutes")
                toggle(L("알림 배너 띄우기", "Show notification banner"), "stop.banner",
                       L("끄면 메뉴 막대 대기열에만 올라와요.", "When off, requests only appear in the menu bar list."))
                toggle(L("터미널로 돌아가면 거두기", "Dismiss when returning to the terminal"), "stop.dismiss_on_return",
                       L("끄면 답장하거나 시간이 지날 때까지 메뉴에 남아요.", "When off, it stays in the menu until you reply or it times out."))
                toggle(L("터미널을 보고 있을 때도 메뉴에 올리기", "Queue even while viewing the terminal"), "stop.queue_when_focused",
                       L("켜면 보고 있는 동안엔 메뉴에만 올리고, 다른 앱으로 가면 알림을 띄워요.",
                         "When on, it goes to the menu while you're in the terminal and notifies once you switch apps."))

                header(L("사용량", "Usage"))
                toggle(L("Copilot 한도를 GitHub에서 가져오기", "Fetch Copilot limits from GitHub"), "usage.copilot_github",
                       L("gh(GitHub CLI)에 로그인된 github.com 계정으로 10분마다 GitHub에 요청해요(네트워크). 끄면 이번 달 사용 횟수만 보여요.",
                         "Asks GitHub every 10 minutes with the github.com account logged in to gh (GitHub CLI). Turn off to stay offline and show only this month's count."))

                header(L("새 세션 (+)", "New session (+)"))
                TextSettingRow(title: L("터미널 명령", "Terminal command"), key: "launch.terminal")
                Text(L("{script}: 폴더로 이동해 에이전트를 실행하는 스크립트. {folder} {agent} {command}도 쓸 수 있어요. 기본값은 macOS 터미널.",
                       "{script}: a script that cd's into the folder and runs the agent. {folder} {agent} {command} also work."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextSettingRow(title: "Claude", key: "launch.claude.command")
                TextSettingRow(title: "Codex", key: "launch.codex.command")
                TextSettingRow(title: "Copilot", key: "launch.copilot.command")

                header(L("에이전트", "Agents"))
                ForEach(menuAgents, id: \.0) { id, label in
                    switchRow(label, "agents.\(id).enabled")
                }
                Text(L("끈 에이전트는 MacAgency가 관여하지 않고 에이전트 자체 프롬프트가 떠요.",
                       "MacAgency stays out of disabled agents; their own prompts appear instead."))
                    .font(.caption2).foregroundStyle(.secondary)

                HStack {
                    Text(L("다음 요청부터 적용돼요.", "Applies from the next request.")).font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    Button(L("기본값으로", "Reset to defaults")) { store.resetSettings() }.font(.caption)
                }
                .padding(.top, 8)

                Divider().padding(.vertical, 4)
                HStack {
                    Text(L("메뉴 막대 앱만 꺼져요. 알림과 승인은 계속 동작해요.", "Only the menu bar app quits. Notifications keep working."))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("MacAgency 종료", "Quit MacAgency")) { NSApplication.shared.terminate(nil) }.font(.caption)
                }
                .padding(.bottom, BundleSetup.isBundled ? 0 : 10)
                if BundleSetup.isBundled {  // 내려받은 앱: 설치한 것을 앱에서 지운다 (저장소에서 쓰면 install.py로)
                    HStack {
                        Spacer()
                        Button(L("MacAgency 제거…", "Uninstall MacAgency…")) { BundleSetup.offerUninstall() }.font(.caption)
                    }
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var menuAgents: [(String, String)] {
        let labels = ["claude": "Claude", "codex": "Codex", "copilot": "Copilot", "antigravity": "Antigravity"]
        return ["claude", "codex", "copilot", "antigravity"]
            .filter { store.settings["agents.\($0).enabled"] != nil }
            .map { ($0, labels[$0] ?? $0) }
    }
}

/// 스크롤 안 내용의 실제 높이 (메뉴 창 높이를 정하는 데 쓴다)
struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State var showSettings = false
    @State private var contentHeight: CGFloat?
    private var maxHeight: CGFloat { CGFloat(store.intSetting("app.max_height", 620)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(nsImage: appIconImage).resizable().frame(width: 22, height: 22)
                Text("MacAgency").font(.title3.bold())
                Spacer()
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
        .onChange(of: showSettings) { _ in contentHeight = nil }  // 화면이 바뀌면 다시 잰다
        .onAppear { store.menuOpened() }
        .onDisappear { store.menuClosed() }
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

@main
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
