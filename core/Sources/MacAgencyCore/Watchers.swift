import Foundation

/// 알림이 떠 있는 동안 '다른 곳에서 이미 응답했는지' 감시한다 (Python macagency/watchers.py).
protocol Watcher {
    mutating func poll() -> String?
}

enum Watchers {
    static func create(_ watch: Watch?) -> Watcher? {
        guard let watch, watch.type == "claude-transcript" else { return nil }
        return ClaudeTranscript(watch.params)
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

    init(_ params: JSONObject) {
        path = params["path"]?.string ?? ""
        mode = params["mode"]?.string ?? ""
        tool = params["tool"]?.string
        toolInput = params["input"]
        agentPID = params["agent_pid"]?.int.map { Int32($0) }
        let requested = toolInput?["command"]?.string?.pyStrip ?? ""
        command = tool == "Bash" && !requested.isEmpty && agentPID != nil ? requested : nil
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
        let now = ProcessInfo.processInfo.systemUptime
        if command != nil && now >= nextCheck {
            nextCheck = now + Self.processInterval
            if !running().subtracting(runningBefore).isEmpty { return "resolved-elsewhere" }  // 터미널에서 승인해 실행이 시작됐다
        }
        return nil
    }
}
