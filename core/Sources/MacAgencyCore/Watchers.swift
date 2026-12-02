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
    var runningBefore = Set<Int32>()
    /// ToolDone: 이 요청과 같은 도구 호출이 끝났다는 표시를 찾을 곳과 이름, 감시를 시작한 시각
    let finished: (folder: String, key: String)?
    let started = Files.now

    init(_ params: JSONObject, finished folder: String? = nil) {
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
        scan()
        stale = candidates.intersection(done)
        prompted = false
        if command != nil { runningBefore = running() }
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

    /// 에이전트 바로 아래에서 이 명령을 실행 중인 셸의 PID들
    func running() -> Set<Int32> {
        guard let agentPID, let command else { return [] }
        var found = Set<Int32>()
        for child in Processes.children(of: agentPID) {
            guard let arguments = Processes.arguments(of: child) else { continue }
            if sameCommand(evaluatedCommand(arguments.joined(separator: " ")), command) { found.insert(child) }
        }
        return found
    }

    mutating func poll() -> String? {
        scan()
        if mode == "prompt" { return prompted ? "prompted" : nil }
        let current = candidates.subtracting(stale)
        if !current.isEmpty && current.isSubset(of: done) { return "resolved-elsewhere" }
        // 터미널에서 승인해 이미 실행이 끝났다 (PostToolUse)
        if let finished, ToolDone.take(finished.folder, finished.key, since: started) { return "resolved-elsewhere" }
        let now = ProcessInfo.processInfo.systemUptime
        if command != nil && now >= nextCheck {
            nextCheck = now + Self.processInterval
            if !running().subtracting(runningBefore).isEmpty { return "resolved-elsewhere" }  // 터미널에서 승인해 실행이 시작됐다
        }
        return nil
    }
}
