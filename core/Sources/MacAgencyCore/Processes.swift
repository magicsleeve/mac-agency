import Darwin
import Foundation

/// 에이전트가 떠 있는 앱(터미널/IDE)을 찾고, 맨 앞 앱과 프로세스를 확인한다.
public enum Processes {
    static let terminalBundles: [(String, String)] = [
        ("apple_terminal", "com.apple.Terminal"),
        ("iterm.app", "com.googlecode.iterm2"),
        ("vscode", "com.microsoft.VSCode"),
        ("cursor", "com.todesktop.230313mzl4w4u92"),
        ("ghostty", "com.mitchellh.ghostty"),
        ("wezterm", "com.github.wez.wezterm"),
    ]

    public static func guessTargetBundle(_ ctx: Context) -> String? {
        if let explicit = ctx.environment["__CFBundleIdentifier"], !explicit.isEmpty { return explicit }
        // Herdr: 셸은 herdr-core(데몬, dev.herdr.core) 아래에서 돌고 화면은 Herdr.app(dev.herdr.app)이 그린다.
        // libghostty를 써서 TERM_PROGRAM=ghostty라 ghostty로 보면 맨 앞 앱과 맞지 않는다
        if let socket = ctx.environment["HC_TERMINAL_SOCKET"], socket.contains("herdr") { return "dev.herdr.app" }
        let terminal = (ctx.environment["TERM_PROGRAM"] ?? "").lowercased()
        for (name, bundle) in terminalBundles where terminal == name || terminal.hasPrefix(name) { return bundle }
        if let vscode = ctx.environment["VSCODE_IPC_HOOK_CLI"], !vscode.isEmpty { return "com.microsoft.VSCode" }
        if ctx.frontmostOverride != nil { return nil }  // 테스트: 실제 프로세스를 뒤지지 않는다
        return outermostAppBundle(ancestorPaths())
    }

    /// 데스크톱 앱 안의 에이전트는 환경 변수로 앱을 알 수 없다. 예: Codex 앱(ChatGPT.app)의
    /// ChatGPT.app ─ Codex (Aperitif).app ─ CodexCLI.app/.../codex 에는 __CFBundleIdentifier·TERM_PROGRAM이 없고,
    /// 맨 앞 앱으로 보이는 것은 가장 바깥 ChatGPT.app(com.openai.codex)이다.
    /// 조상 프로세스(가까운 것부터)의 실행 파일 경로 중 가장 바깥 조상의, 경로상 가장 바깥 .app 번들 id
    static func outermostAppBundle(_ paths: [String]) -> String? {
        for path in paths.reversed() {
            guard let range = path.range(of: ".app/") else { continue }
            let app = String(path[..<range.lowerBound]) + ".app"
            if let id = Bundle(path: app)?.bundleIdentifier, !id.isEmpty { return id }
        }
        return nil
    }

    static func ancestorPaths() -> [String] { ancestors().map { $0.path } }

    /// 이 프로세스의 조상(부모부터, launchd 제외)과 실행 파일 경로
    static func ancestors() -> [(pid: Int32, path: String)] {
        var paths: [(pid: Int32, path: String)] = []
        var pid = getppid()
        for _ in 0..<16 {
            guard pid > 1, let (parent, _) = info(pid) else { break }
            if let path = executablePath(pid) { paths.append((pid, path)) }
            pid = parent
        }
        return paths
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    /// 에이전트와 훅·MCP 서버 사이에 끼는 프로세스: 셸, env, python 실행기. 이것들을 건너뛴 첫 조상이 에이전트다
    static let passThrough: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "env", "login"]

    static func passesThrough(_ name: String) -> Bool {
        var base = (name.pyStrip as NSString).lastPathComponent
        while base.hasPrefix("-") { base.removeFirst() }
        return passThrough.contains(base) || base.lowercased().hasPrefix("python")
    }

    /// (부모 PID, 실행 이름). 프로세스가 없으면 nil
    static func info(_ pid: Int32) -> (parent: Int32, name: String)? {
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &process, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: process.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return (process.kp_eproc.e_ppid, name)
    }

    /// 프로세스가 시작한 시각(1970 기준 초). 프로세스가 없으면 nil
    static func startTime(_ pid: Int32) -> Double? {
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &process, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = process.kp_proc.p_un.__p_starttime
        return start.tv_sec == 0 ? nil : Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    /// 이 프로세스(훅 또는 MCP 서버)를 실행한 에이전트 프로세스의 PID
    public static func agentPID(_ ctx: Context) -> Int? {
        if let pid = ctx.environment["MACAGENCY_AGENT_PID"] { return Int(pid) }  // 테스트용
        if ctx.frontmostOverride != nil { return nil }  // 테스트: 실제 프로세스를 뒤지지 않는다
        var pid = getppid()
        for _ in 0..<6 {
            guard let (parent, name) = info(pid), !name.isEmpty else { return nil }
            if !passesThrough(name) { return Int(pid) }
            if parent <= 1 { return nil }
            pid = parent
        }
        return nil
    }

    /// 명령을 실행해 출력을 돌려준다 (timeout초가 지나면 끝낸다)
    static func output(_ executable: String, _ arguments: [String], timeout: Double = 3, includeErrors: Bool = false,
                       status: UnsafeMutablePointer<Int32>? = nil, environment: [String: String]? = nil) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = includeErrors ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        status?.pointee = process.terminationStatus
        return String(decoding: data, as: UTF8.self)
    }

    /// 사용자가 이 세션에 직접 입력했을 때(프롬프트 제출·세션 시작) 맨 앞 앱: 그 세션을 띄운 터미널이다.
    /// 자동 압축(compact)으로 다시 시작하거나 맨 앞이 이 앱 자신(메뉴·알림)이면 터미널이 아닐 수 있어 남기지 않는다
    static let ownBundles: Set<String> = ["com.emuggie.macagency.menubar", "com.emuggie.macagency.notifier"]

    public static func observedTerminal(_ event: String, _ payload: JSONObject, _ ctx: Context) -> String? {
        let name = event.lowercased()
        let typed = name.hasPrefix("userprompt") || (name == "sessionstart" && payload["source"]?.string != "compact")
        guard typed, let front = frontmostBundle(ctx), !ownBundles.contains(front) else { return nil }
        return front
    }

    /// lsappinfo는 번들 id가 없는 앱이면 "[ NULL ]"을 돌려준다. 예전엔 이 글자가 대상 앱으로 저장돼,
    /// 터미널을 보고 있어도 알림이 떴다(2026-12-22). 이미 저장된 값도 모르는 것으로 본다
    static func validBundle(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value != "[ NULL ]" else { return nil }
        return value
    }

    public static func frontmostBundle(_ ctx: Context) -> String? {
        if let override = ctx.frontmostOverride { return override.isEmpty ? nil : override }  // 테스트용
        let front = output("/usr/bin/lsappinfo", ["front"]).pyStrip
        if validBundle(front) == nil { return nil }  // 맨 앞 앱이 없을 때
        // "CFBundleIdentifier"="com.jetbrains.pycharm"
        let info = output("/usr/bin/lsappinfo", ["info", "-only", "bundleid", front])
        let value = info.components(separatedBy: "=").last?.pyStrip.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
        return validBundle(value)
    }

    /// pid의 자식 프로세스들
    static func children(of pid: Int32) -> [Int32] {
        var buffer = [Int32](repeating: 0, count: 2048)
        let count = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        return count > 0 ? Array(buffer.prefix(Int(count))) : []
    }

    /// 프로세스의 인자 목록 (ps -ww의 command와 같은 내용)
    static func arguments(of pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }  // 실행 파일 경로
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < argc && index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }
}

/// 자식 프로세스. Foundation Process는 인자를 파일 시스템 표현(NFD)으로 바꿔 한글이 자모로 풀린다.
/// 알림 제목·본문을 그대로 넘기려고 posix_spawn을 직접 쓴다.
final class Child {
    let pid: pid_t
    private var outputFD: Int32?
    private var exited = false

    private init(pid: pid_t, outputFD: Int32?) {
        self.pid = pid
        self.outputFD = outputFD
    }

    /// captureOutput: stdout을 읽는다(아니면 /dev/null). newSession: 새 세션으로 떼어 낸다 (기다리지 않는 알림)
    static func spawn(_ path: String, _ arguments: [String], captureOutput: Bool, newSession: Bool = false,
                      directory: String? = nil, environment: [String: String]? = nil) -> Child? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var fds: [Int32] = [-1, -1]
        if captureOutput {
            guard pipe(&fds) == 0 else { return nil }
            posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
            posix_spawn_file_actions_addclose(&actions, fds[0])
            posix_spawn_file_actions_addclose(&actions, fds[1])
        } else {
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // 부모가 SIGTERM을 무시하도록 바꿔 뒀다면 그 설정이 자식에게 물려진다. 자식이 종료 신호를 받도록 기본값으로 돌린다
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGTERM)
        sigaddset(&defaults, SIGINT)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        // 백그라운드 스레드(Dispatch)는 신호를 막아 둔다. 막힌 신호 마스크도 자식에게 물려지므로 비운다
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | (newSession ? POSIX_SPAWN_SETSID : 0)))
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?]? = environment.map { $0.map { strdup("\($0.key)=\($0.value)") } + [nil] }
        defer { envp?.forEach { free($0) } }
        var pid: pid_t = 0
        let status = envp.map { posix_spawn(&pid, path, &actions, &attributes, argv, $0) }
            ?? posix_spawn(&pid, path, &actions, &attributes, argv, environ)
        if captureOutput { close(fds[1]) }
        guard status == 0 else {
            if captureOutput { close(fds[0]) }
            return nil
        }
        return Child(pid: pid, outputFD: captureOutput ? fds[0] : nil)
    }

    /// 기다리지 않고 새 세션으로 띄운다(터미널 열기, 앱으로 이동). 끝나면 전용 스레드가 거둔다:
    /// 거두지 않으면 상주하는 메뉴 막대 앱에 끝난 자식(좀비)이 하나씩 쌓인다
    static func detach(_ path: String, _ arguments: [String], directory: String? = nil) {
        guard let child = spawn(path, arguments, captureOutput: false, newSession: true, directory: directory) else { return }
        let pid = child.pid
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
    }

    var isRunning: Bool {
        if exited { return false }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == 0 { return true }
        exited = true
        return false
    }

    func terminate() { if !exited { kill(pid, SIGTERM) } }
    func forceKill() { if !exited { kill(pid, SIGKILL) } }

    /// 끝까지 읽은 stdout (captureOutput일 때만)
    func readOutput() -> Data {
        guard let fd = outputFD else { return Data() }
        outputFD = nil
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return handle.readDataToEndOfFile()
    }

    deinit { if let fd = outputFD { close(fd) } }
}

/// Python shlex.split (POSIX). 닫히지 않은 따옴표면 오류
func shlexSplit(_ text: String) throws -> [String] {
    var words: [String] = []
    var current = ""
    var inWord = false
    var quote: Character?
    var iterator = Array(text)
    var index = 0
    while index < iterator.count {
        let char = iterator[index]
        if let open = quote {
            if char == open {
                quote = nil
            } else if open == "\"", char == "\\", index + 1 < iterator.count, ["\"", "\\"].contains(iterator[index + 1]) {
                index += 1
                current.append(iterator[index])
            } else {
                current.append(char)
            }
        } else if char == "'" || char == "\"" {
            quote = char
            inWord = true
        } else if char == "\\" {
            inWord = true
            if index + 1 < iterator.count { index += 1; current.append(iterator[index]) }
        } else if char.isWhitespace {
            if inWord { words.append(current); current = ""; inWord = false }
        } else {
            current.append(char)
            inWord = true
        }
        index += 1
    }
    iterator.removeAll()
    if quote != nil { throw PayloadError("No closing quotation") }
    if inWord { words.append(current) }
    return words
}
