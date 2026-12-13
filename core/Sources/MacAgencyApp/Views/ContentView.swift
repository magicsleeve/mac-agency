import AppKit
import MacAgencyCore
import SwiftUI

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
