import AppKit
import Carbon.HIToolbox
import MacAgencyCore
import SwiftUI
import UniformTypeIdentifiers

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

/// 앱 하나의 알림 방식: 승인 요청·작업 완료·직접 보낸 메시지를 따로 고른다
struct AppModeRow: View {
    @EnvironmentObject var store: Store
    let app: AppRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(app.name.isEmpty ? L("알 수 없음", "Unknown") : app.name).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { store.forgetApp(app.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).font(.caption2).foregroundStyle(.tertiary)
                    .help(L("목록에서 지우기. 다시 쓰면 기본값으로 추가돼요", "Remove from the list. It comes back with defaults when used again"))
            }
            .help(app.path)
            AppModePickers(id: app.id, permission: app.permission, stop: app.stop, message: app.message ?? Apps.inherit)
        }
    }
}

/// 승인 요청·작업 완료·메시지 방식 고르기. id가 Apps.inherit이면 기본값 자체라 "기본값" 선택지가 없다
struct AppModePickers: View {
    @EnvironmentObject var store: Store
    let id: String
    let permission: String
    let stop: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                picker(L("승인 요청", "Permission"), "permission", permission)
                picker(L("작업 완료", "Complete"), "stop", stop)
                Spacer(minLength: 0)
            }
            picker(L("보낸 메시지", "Messages"), "message", message)
                .help(L("이 프로그램이 macagency-cli notify로 직접 보낸 알림", "Notifications this program sends with macagency-cli notify"))
        }
    }

    private func picker(_ title: String, _ kind: String, _ mode: String) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { mode }, set: { store.setAppMode(id, kind, $0) })) {
                if id != Apps.inherit { Text(L("기본값", "Default")).tag(Apps.inherit) }
                Text(L("알림", "Notify")).tag("notify")
                if kind != "message" { Text(L("메뉴에만", "Menu only")).tag("menu") }
                Text(L("무시", "Ignore")).tag("ignore")
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var draggingAgent: String?
    /// 펼친 카테고리 (쉼표 구분). 처음엔 모두 접혀 있고, 앱을 다시 켜도 유지된다
    @AppStorage("settings.openSections") private var openSections = ""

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

    private var typingBlocked: Bool {
        store.settings["keyboard.dismiss_on_typing"] == .bool(true) && !KeyboardWatcher.granted
    }

    /// 접었다 펴는 카테고리. attention: 접혀 있어도 안에 고칠 것이 있음을 주황 점으로 알린다
    @ViewBuilder
    private func section<Content: View>(_ id: String, _ title: String, attention: Bool = false,
                                        @ViewBuilder content: () -> Content) -> some View {
        let ids = openSections.split(separator: ",").map(String.init)
        let isOpen = ids.contains(id)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                openSections = (isOpen ? ids.filter { $0 != id } : ids + [id]).joined(separator: ",")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption2.bold()).frame(width: 10)
                    Text(title).font(.subheadline.bold())
                    if attention && !isOpen { Circle().fill(.orange).frame(width: 6, height: 6) }
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
                .contentShape(Rectangle())  // 글자 옆 빈 곳을 눌러도 접고 편다
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
            if isOpen { content() }
        }
        .padding(.bottom, isOpen ? 6 : 0)
    }

    var body: some View {
        if let loaded = store.state?.settings, loaded.schema != supportedSettingsSchema {
            Text(L("설정 형식 v\(loaded.schema)를 모릅니다 — 앱을 다시 빌드하세요 (app/build.sh)",
                   "Unknown settings format v\(loaded.schema) — rebuild the app (app/build.sh)"))
                .font(.caption).foregroundStyle(.orange).padding(.vertical, 12)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Color.clear.frame(height: 2)
                section("general", L("일반", "General"), attention: store.hotKeyFailed) {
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
                }

                section("permission", L("승인 요청", "Permission requests")) {
                    timeout("permission.timeout_minutes")
                    toggle(L("알림 배너 띄우기", "Show notification banner"), "permission.banner",
                           L("끄면 메뉴 막대 대기열에만 올라와요.", "When off, requests only appear in the menu bar list."))
                    toggle(L("Claude 앱 세션도 알림 배너 띄우기", "Also show banners for Claude app sessions"), "permission.banner_in_agent_app",
                           L("Claude 데스크톱 앱이 같은 요청을 직접 알려요. 끄면 메뉴 막대 대기열에만 올라와요.",
                             "The Claude desktop app already notifies for these. When off, they only appear in the menu bar list."))
                }

                section("stop", L("작업 완료", "Task complete")) {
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
                }

                section("typing", L("키 입력", "Typing"), attention: typingBlocked) {
                    toggle(L("터미널에서 키를 누르면 거두기", "Dismiss when typing in the terminal"), "keyboard.dismiss_on_typing",
                           L("승인 요청·작업 완료를 기다리는 동안 그 세션의 터미널에서 키를 누르면 메뉴·알림에서 거두고 터미널에서 답하게 해요. 입력 모니터링 권한이 필요해요(어떤 키인지는 읽지 않아요). 같은 터미널 앱의 다른 창에서 눌러도 거둬요.",
                             "While a request waits, pressing a key in that session's terminal removes it from the menu and notifications so you answer in the terminal. Needs Input Monitoring permission (which keys are pressed is not read). Typing in another window of the same terminal app also dismisses it."))
                    if typingBlocked {
                        HStack {
                            Text(L("입력 모니터링 권한이 없어요", "Input Monitoring is not allowed"))
                                .font(.caption).foregroundStyle(.orange)
                            Spacer()
                            Button(L("시스템 설정 열기", "Open System Settings")) { KeyboardWatcher.openSettings() }
                                .controlSize(.small)
                        }
                    }
                }

                section("updates", L("업데이트", "Updates")) {
                    toggle(L("새 버전 확인", "Check for new versions"), "app.update_check",
                           L("6시간마다 GitHub(공개 저장소)에서 최신 릴리즈를 확인해요(네트워크, 계정 정보는 보내지 않아요). 새 버전이 있으면 새로고침 버튼 옆에 아이콘이 떠요.",
                             "Checks the latest release on GitHub (public repository) every 6 hours (network, no account info sent). When a new version is out, an icon appears next to the refresh button."))
                }

                section("usage", L("사용량", "Usage")) {
                    toggle(L("Copilot 한도를 GitHub에서 가져오기", "Fetch Copilot limits from GitHub"), "usage.copilot_github",
                           L("gh(GitHub CLI)에 로그인된 github.com 계정으로 10분마다 GitHub에 요청해요(네트워크). 끄면 이번 달 사용 횟수만 보여요.",
                             "Asks GitHub every 10 minutes with the github.com account logged in to gh (GitHub CLI). Turn off to stay offline and show only this month's count."))

                    toggle(L("Kiro 한도를 kiro-cli로 가져오기", "Fetch Kiro limits with kiro-cli"), "usage.kiro_cli",
                           L("메뉴를 열 때 10분마다 kiro-cli로 /usage를 실행해요(kiro-cli가 로그인된 계정으로 네트워크 요청). 끄면 세션 기록의 이번 달 크레딧 합계만 보여요.",
                             "Runs /usage with kiro-cli every 10 minutes while the menu is open (network, using kiro-cli's login). Turn off to show only this month's total from session logs."))

                    toggle(L("Antigravity 한도를 agy로 가져오기", "Fetch Antigravity limits with agy"), "usage.antigravity_cli",
                           L("메뉴를 열 때 10분마다 agy로 /usage를 실행해요(agy가 로그인된 계정으로 네트워크 요청, 약 10초). 끄면 Antigravity 사용량은 표시하지 않아요.",
                             "Runs /usage with agy every 10 minutes while the menu is open (network, using agy's sign-in, about 10 s). Turn off to hide Antigravity usage."))
                }

                section("launch", L("새 세션 (+)", "New session (+)")) {
                    TextSettingRow(title: L("터미널 명령", "Terminal command"), key: "launch.terminal")
                    Text(L("{script}: 폴더로 이동해 에이전트를 실행하는 스크립트. {folder} {agent} {command}도 쓸 수 있어요. 기본값은 macOS 터미널.",
                           "{script}: a script that cd's into the folder and runs the agent. {folder} {agent} {command} also work."))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    TextSettingRow(title: "Claude", key: "launch.claude.command")
                    TextSettingRow(title: "Codex", key: "launch.codex.command")
                    TextSettingRow(title: "Copilot", key: "launch.copilot.command")
                    TextSettingRow(title: "Kiro", key: "launch.kiro.command")
                }

                section("apps", L("앱별 알림", "Notifications by app")) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("기본값", "Default")).font(.callout.bold())
                        AppModePickers(id: Apps.inherit, permission: store.state?.app_defaults?.permission ?? "notify",
                                       stop: store.state?.app_defaults?.stop ?? "notify",
                                       message: store.state?.app_defaults?.message ?? "notify")
                        Text(L("새로 추가된 앱과 '기본값'으로 둔 앱에 적용돼요.", "Applies to newly added apps and apps set to Default."))
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    ForEach(store.state?.apps ?? []) { AppModeRow(app: $0) }
                    Text((store.state?.apps ?? []).isEmpty
                         ? L("에이전트를 띄우거나 메시지를 보낸 앱이 여기에 자동으로 추가돼요.", "Apps that run agents or send messages are added here automatically.")
                         : L("에이전트를 띄우거나 메시지를 보낸 앱이 자동으로 추가돼요. '무시'는 MacAgency가 관여하지 않고 그 앱이나 에이전트가 직접 물어요.",
                             "Apps that run agents or send messages are added automatically. Ignore: MacAgency stays out, and the app or agent asks itself."))
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                section("agents", L("에이전트", "Agents")) {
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
                }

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
