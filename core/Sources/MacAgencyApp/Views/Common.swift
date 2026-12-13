import AppKit
import MacAgencyCore
import SwiftUI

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
