import AppKit
import Carbon.HIToolbox
import Combine
import MacAgencyCore
import SwiftUI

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
