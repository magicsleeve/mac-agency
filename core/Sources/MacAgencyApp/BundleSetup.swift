import AppKit
import MacAgencyCore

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
