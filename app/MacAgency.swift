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
    let agents: [AgentState]
    let settings: SettingsState?  // 나중에 추가된 필드 (없으면 설정 화면을 숨긴다)
    let language: String?  // 나중에 추가된 필드
}

enum SettingValue: Decodable, Equatable {
    case bool(Bool)
    case int(Int)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        self = .string(try container.decode(String.self))
    }

    var arg: String {
        switch self {
        case .bool(let value): return value ? "true" : "false"
        case .int(let value): return String(value)
        case .string(let value): return value
        }
    }
}

// MARK: - 언어 (한국어·영어)

/// 화면 언어. Python(menu-state의 "language")이 설정·시스템 언어로 정한 값을 따른다. 읽기 전엔 시스템 언어.
var appLanguage: String = Locale.preferredLanguages.first(where: { $0.hasPrefix("ko") || $0.hasPrefix("en") })
    .map { $0.hasPrefix("ko") ? "ko" : "en" } ?? "en"

func L(_ ko: String, _ en: String) -> String { appLanguage == "ko" ? ko : en }

let supportedSettingsSchema = 1

struct SettingsState: Decodable {
    let schema: Int
    let values: [String: SettingValue]
    let timeout_choices: [Int]
    let language_choices: [String]?
}

struct AgentState: Decodable, Identifiable {
    let id: String
    let label: String
    let installed: Bool
    let pending_count: Int
    let usage: [UsageRow]
    let pending: [PendingItem]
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
}

// MARK: - 실행 도우미

enum Paths {
    static let root: String = {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "MacAgencyRoot") as? String { return configured }
        return FileManager.default.currentDirectoryPath
    }()
    // Python 쪽(macagency/paths.py)과 같은 환경변수를 따른다 (테스트용)
    static let env = ProcessInfo.processInfo.environment
    static let stateHome = env["MACAGENCY_HOME"] ?? NSHomeDirectory() + "/Library/Application Support/macagency"
    static let pending = env["MACAGENCY_STATE_DIR"] ?? stateHome + "/pending"
    static let usage = stateHome + "/usage"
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
    var hasWarnings: Bool { !(state?.warnings.isEmpty ?? true) || error != nil }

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

struct PendingCard: View {
    @EnvironmentObject var store: Store
    let item: PendingItem
    @State private var showAll = false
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
            }
            if !item.project.isEmpty {
                Text(item.project).font(.caption).foregroundStyle(.secondary)
            }
            if !item.body.isEmpty {
                Text(item.body)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(showAll ? nil : 3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                    .onTapGesture { showAll.toggle() }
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
                HStack {
                    Spacer()
                    Button(L("창으로 이동", "Open window")) { store.respond(item, "click") }.disabled(busy)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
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

struct AgentSection: View {
    let agent: AgentState
    @State var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                    Text(agent.label).font(.headline)
                    let approvals = agent.pending.filter { $0.kind == "permission" }.count
                    let replies = agent.pending.count - approvals
                    if approvals > 0 { Badge(text: L("승인 대기 \(approvals)", "\(approvals) to approve"), color: .orange) }
                    if replies > 0 { Badge(text: L("응답 대기 \(replies)", "\(replies) to reply"), color: .blue) }
                    Spacer()
                    if !agent.installed {
                        Text(L("훅 미설치", "Hooks not installed")).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(agent.usage, id: \.self) { UsageRowView(row: $0) }
            if expanded {
                if agent.pending.isEmpty {
                    Text(L("대기 중인 요청 없음", "No pending requests")).font(.caption).foregroundStyle(.secondary).padding(.leading, 18)
                } else {
                    ForEach(agent.pending) { PendingCard(item: $0) }
                }
            }
        }
        .padding(.vertical, 6)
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
        Binding(get: { if case .int(let value)? = store.settings[key] { return value } else { return 30 } },
                set: { store.setSetting(key, .int($0)) })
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
                .padding(.vertical, 8)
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

struct ContentView: View {
    @EnvironmentObject var store: Store
    var expandAll = false
    @State var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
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
            Divider()
            ScrollView {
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
                        AgentSection(agent: agent, expanded: expandAll)
                    }
                }
                .padding(.horizontal, 12)
                }
            }
            .frame(maxHeight: 620)
            Divider()
            HStack {
                Spacer()
                Button(L("종료", "Quit")) { NSApplication.shared.terminate(nil) }.buttonStyle(.borderless).font(.caption)
            }
            .padding(8)
        }
        .frame(width: 380)
        .onAppear { store.menuOpened() }
        .onDisappear { store.menuClosed() }
    }
}

struct MenuLabel: View {
    @ObservedObject var store: Store

    var body: some View {
        if store.pendingCount > 0 {
            HStack(spacing: 2) {
                Image(systemName: "bell.badge.fill")
                Text("\(store.pendingCount)")
            }
        } else if store.hasWarnings {
            Image(systemName: "exclamationmark.triangle")
        } else {
            Image(systemName: "bell")
        }
    }
}

/// --snapshot <png>: 메뉴 내용을 그림으로 저장하고 끝낸다 (화면 확인용). --expand: 모든 에이전트를 펼친다. --settings: 설정 화면.
@MainActor
func snapshotIfRequested(_ store: Store) {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return }
    let path = args[index + 1]
    Task { @MainActor in
        await store.refresh()
        // 실제 창에 띄워 AppKit이 그린 그대로 저장한다 (ImageRenderer는 스크롤·버튼을 그리지 못한다)
        let host = NSHostingView(rootView: ContentView(expandAll: args.contains("--expand"),
                                                       showSettings: args.contains("--settings")).environmentObject(store)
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
    @StateObject private var store = Store()

    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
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
