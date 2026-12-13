import AppKit
import MacAgencyCore
import SwiftUI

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
