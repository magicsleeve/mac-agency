import Foundation

/// 알림이 떠 있는 동안 '다른 곳에서 이미 응답했는지' 감시한다.
protocol Watcher {
    mutating func poll() -> String?
}

enum Watchers {
    static func create(_ watch: Watch?, _ ctx: Context) -> Watcher? {
        guard let watch, watch.type == "claude-transcript" else { return nil }
        return ClaudeTranscript(watch.params, finished: ToolDone.directory(ctx))
    }
}

/// 끝난 도구 호출 표시: PostToolUse 훅이 남기고 ClaudeTranscript가 본다.
/// REPL 안의 명령은 스크립트 전체가 끝나야 transcript에 결과가 남고, 실행 중 감시(1초마다)는 그 사이에 끝난
/// 짧은 명령을 놓친다. 그 사이 터미널에서 승인해 이미 실행된 요청이 메뉴에 남지 않게 한다.
/// 파일: <state_home>/tool-done/<세션·도구·입력 해시> (내용: 기록 시각)
enum ToolDone {
    static let keepSeconds = 3600.0

    static func directory(_ ctx: Context) -> String { ctx.stateHome + "/tool-done" }

    /// Bash는 명령만 비교한다 (입력의 다른 필드는 훅마다 다를 수 있다)
    static func key(_ session: String, _ tool: String, _ input: JSON) -> String {
        let identity = tool == "Bash" ? (input["command"]?.string?.pyStrip ?? "") : input.dumps()
        return String(Files.sha1Hex(session + "\n" + tool + "\n" + identity).prefix(24))
    }

    /// PostToolUse가 부른다. 도구 호출마다 오므로, 그 세션에 승인 대기 중인 요청이 있을 때만 남긴다
    static func mark(_ session: String, _ tool: String, _ input: JSON, _ ctx: Context) {
        guard !session.isEmpty, !tool.isEmpty,
              Pending.load(ctx).contains(where: { $0["session"]?.string == session && $0["kind"]?.string == "permission" })
        else { return }
        let folder = directory(ctx)
        for name in listDirectory(folder) {
            if let mtime = modificationTime(folder + "/" + name), Files.now - mtime > keepSeconds { Files.remove(folder + "/" + name) }
        }
        try? Files.atomicWrite(folder + "/" + key(session, tool, input), String(Files.now))
    }

    /// since 이후에 끝났으면 표시를 지우고 true
    static func take(_ folder: String, _ key: String, since: Double) -> Bool {
        let path = folder + "/" + key
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), let at = Double(text.pyStrip), at >= since else {
            return false
        }
        Files.remove(path)
        return true
    }
}

/// Claude Code가 명령을 실행하는 셸(`zsh -c ... && eval '<명령>' < /dev/null && ...`)에서 <명령>을 꺼낸다
func evaluatedCommand(_ commandLine: String) -> String? {
    guard let range = commandLine.range(of: "&& eval ", options: .backwards) else { return nil }
    let rest = String(commandLine[commandLine.index(range.lowerBound, offsetBy: 3)...])
    guard let words = try? shlexSplit(rest), words.count > 1, words[0] == "eval" else { return nil }
    return words[1].pyStrip
}

/// 실행할 때 앞에 cd가 붙거나 빠질 수 있다 ("cd '<폴더>' && <명령>")
func sameCommand(_ running: String?, _ requested: String) -> Bool {
    guard let running, !running.isEmpty else { return false }
    return running == requested || running.hasSuffix("&& " + requested) || requested.hasSuffix("&& " + running)
}

/// Claude Code transcript(jsonl)를 따라 읽는다.
/// mode=tool: 이름·입력이 같은 tool_use에 결과(tool_result)가 기록되면 터미널 등에서 응답한 것이다.
///   transcript엔 명령이 끝나야 결과가 기록되므로, Bash는 agent_pid 아래에서 같은 명령이 실행되기 시작했는지도 본다.
/// mode=prompt: 사용자가 새 메시지를 보내면 돌아온 것이다.
struct ClaudeTranscript: Watcher {
    static let processInterval = 1.0

    let path: String
    let mode: String
    let tool: String?
    let toolInput: JSON?
    var position: UInt64 = 0
    var candidates = Set<String?>()
    var done = Set<String?>()
    var prompted = false
    var stale = Set<String?>()
    let agentPID: Int32?
    let command: String?
    var nextCheck = 0.0
    /// ToolDone: 이 요청과 같은 도구 호출이 끝났다는 표시를 찾을 곳과 이름
    let finished: (folder: String, key: String)?
    /// 에이전트가 자식을 띄울 때마다 바로 확인한다 (REPL 안의 짧은 명령은 0.01초 만에 끝나 1초 감시로는 못 본다)
    let forks: ForkWatch?
    /// 이 시각 뒤에 시작했거나 끝난 같은 명령만 이 요청의 응답으로 본다. 훅 프로세스가 시작한 시각:
    /// 감시를 시작한 시각으로 하면, 터미널에서 바로 승인해 감시보다 먼저 시작한 명령을 놓친다(2026-12-16)
    let since: Double

    init(_ params: JSONObject, finished folder: String? = nil, since: Double? = nil) {
        self.since = since ?? Processes.startTime(getpid()) ?? Files.now
        path = params["path"]?.string ?? ""
        mode = params["mode"]?.string ?? ""
        tool = params["tool"]?.string
        toolInput = params["input"]
        agentPID = params["agent_pid"]?.int.map { Int32($0) }
        let requested = toolInput?["command"]?.string?.pyStrip ?? ""
        command = tool == "Bash" && !requested.isEmpty && agentPID != nil ? requested : nil
        if let folder, let tool, let toolInput, let session = params["session"]?.string, !session.isEmpty {
            finished = (folder, ToolDone.key(session, tool, toolInput))
        } else {
            finished = nil
        }
        if let agentPID, let command {
            let since = self.since
            forks = ForkWatch(agentPID) { child in Self.runs(child, command, since: since) }
        } else {
            forks = nil
        }
        scan()
        stale = candidates.intersection(done)
        prompted = false
    }

    /// child가 since 뒤에 시작해 이 명령을 실행하는 셸인지. 아직 셸로 바뀌기 전이면 nil
    static func runs(_ child: Int32, _ command: String, since: Double) -> Bool? {
        guard let start = Processes.startTime(child), start >= since else { return false }
        guard let arguments = Processes.arguments(of: child) else { return nil }
        let line = arguments.joined(separator: " ")
        guard line.contains("&& eval ") else { return nil }
        return sameCommand(evaluatedCommand(line), command)
    }

    mutating func scan() {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: position)
        let chunk = (try? handle.readToEnd()) ?? Data()
        guard let lastNewline = chunk.lastIndex(of: 0x0A) else { return }  // 마지막 줄은 아직 쓰는 중일 수 있다
        let complete = chunk[chunk.startIndex...lastNewline]
        position += UInt64(complete.count)
        for line in String(decoding: complete, as: UTF8.self).pyLines {
            guard line.contains("\"tool_use\"") || line.contains("\"tool_result\"") || line.contains("\"user\"") else { continue }
            guard let record = (try? JSON.parse(line))?.object else { continue }
            let content = record["message"]?["content"]
            if record["type"]?.string == "user" {
                if content?.string != nil || (content?.array ?? []).contains(where: { $0["type"]?.string == "text" }) {
                    prompted = true
                }
            }
            for block in content?.array ?? [] {
                guard block.object != nil else { continue }
                if block["type"]?.string == "tool_use", block["name"]?.string == tool, (block["input"] ?? .null) == (toolInput ?? .null) {
                    candidates.insert(block["id"]?.string)
                } else if block["type"]?.string == "tool_result" {
                    done.insert(block["tool_use_id"]?.string)
                }
            }
        }
    }

    /// 에이전트 바로 아래에서 since 뒤에 이 명령을 실행하기 시작한 셸의 PID들
    func running() -> Set<Int32> {
        guard let agentPID, let command else { return [] }
        var found = Set<Int32>()
        for child in Processes.children(of: agentPID) where Self.runs(child, command, since: since) == true {
            found.insert(child)
        }
        return found
    }

    mutating func poll() -> String? {
        scan()
        if mode == "prompt" { return prompted ? "prompted" : nil }
        let current = candidates.subtracting(stale)
        if !current.isEmpty && current.isSubset(of: done) { return "resolved-elsewhere" }
        // 터미널에서 승인해 이미 실행이 끝났다 (PostToolUse)
        if let finished, ToolDone.take(finished.folder, finished.key, since: since) { return "resolved-elsewhere" }
        if forks?.matched == true { return "resolved-elsewhere" }
        let now = ProcessInfo.processInfo.systemUptime
        if command != nil && now >= nextCheck {
            nextCheck = now + Self.processInterval
            if !running().isEmpty { return "resolved-elsewhere" }  // 터미널에서 승인해 실행이 시작됐다
        }
        return nil
    }
}

/// 에이전트 프로세스가 자식을 띄우면(kqueue NOTE_FORK) 그 자리에서 새 자식들을 확인한다.
/// 셸은 띄운 직후엔 아직 에이전트의 인자를 갖고 있어 잠깐(최대 0.05초) 다시 본다. 이 객체가 사라지면 스레드도 끝난다.
final class ForkWatch {
    private let state = State()

    final class State {
        let lock = NSLock()
        var matched = false
        var stopped = false
        func get<T>(_ read: (State) -> T) -> T { lock.lock(); defer { lock.unlock() }; return read(self) }
    }

    var matched: Bool { state.get { $0.matched } }

    init?(_ agent: Int32, _ check: @escaping (Int32) -> Bool?) {
        let queue = kqueue()
        guard queue >= 0 else { return nil }
        var change = kevent(ident: UInt(agent), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_CLEAR),
                            fflags: UInt32(NOTE_FORK), data: 0, udata: nil)
        guard kevent(queue, &change, 1, nil, 0, nil) == 0 else { close(queue); return nil }
        let state = self.state
        Thread.detachNewThread {
            defer { close(queue) }
            var known = Set<Int32>(Processes.children(of: agent))  // 이미 확인한(셸이 아니거나 다른 명령) 자식
            while !state.get({ $0.stopped || $0.matched }) {
                var event = kevent()
                var wait = timespec(tv_sec: 0, tv_nsec: 300_000_000)
                guard kevent(queue, nil, 0, &event, 1, &wait) > 0 else { continue }
                let deadline = ProcessInfo.processInfo.systemUptime + 0.05
                repeat {
                    var pending = false
                    for child in Processes.children(of: agent) where !known.contains(child) {
                        switch check(child) {
                        case true?: state.get { $0.matched = true }; return
                        case false?: known.insert(child)
                        case nil: pending = true
                        }
                    }
                    if !pending { break }
                    usleep(1000)
                } while ProcessInfo.processInfo.systemUptime < deadline
            }
        }
    }

    deinit { state.get { $0.stopped = true } }
}
