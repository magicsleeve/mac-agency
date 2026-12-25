import AppKit
import MacAgencyCore
import SwiftUI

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
            let place = [item.project, item.app ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            if !place.isEmpty || waiting > 1 {
                HStack {
                    Text(place).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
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
