import Foundation

// Python 문자열 동작을 흉내 내는 도우미. 길이·자르기는 Python처럼 유니코드 코드 포인트 기준이다.

/// Python str.isspace()
func isPythonSpace(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value)
}

extension String {
    var scalarCount: Int { unicodeScalars.count }

    func scalarPrefix(_ count: Int) -> String {
        String(String.UnicodeScalarView(unicodeScalars.prefix(max(0, count))))
    }

    /// Python str.strip()
    var pyStrip: String {
        let scalars = Array(unicodeScalars)
        var start = 0, end = scalars.count
        while start < end, isPythonSpace(scalars[start]) { start += 1 }
        while end > start, isPythonSpace(scalars[end - 1]) { end -= 1 }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    /// Python str.split() (인자 없음)
    var pyWords: [String] {
        var words: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            if isPythonSpace(scalar) {
                if !current.isEmpty { words.append(String(current)); current = String.UnicodeScalarView() }
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { words.append(String(current)) }
        return words
    }

    /// Python str.splitlines()
    var pyLines: [String] {
        let breaks: Set<UInt32> = [0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029]
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var previousCR = false
        for scalar in unicodeScalars {
            if previousCR && scalar.value == 0x0A { previousCR = false; continue }
            previousCR = false
            if breaks.contains(scalar.value) {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                previousCR = scalar.value == 0x0D
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { lines.append(String(current)) }
        return lines
    }

    /// Python str.find (코드 포인트 위치, 없으면 -1)
    func pyFind(_ needle: String) -> Int {
        guard let range = range(of: needle) else { return -1 }
        return unicodeScalars.distance(from: unicodeScalars.startIndex, to: range.lowerBound.samePosition(in: unicodeScalars) ?? unicodeScalars.startIndex)
    }

    /// Python str.isdigit() (빈 문자열은 False)
    var pyIsDigit: Bool {
        !isEmpty && unicodeScalars.allSatisfy { $0.properties.numericType == .digit || $0.properties.numericType == .decimal }
    }
}

public enum Summary {
    public static let bodyLimit = 200
    public static let detailLimit = 200_000  // 카드를 눌러 여는 창에 보여 줄 전체 내용

    public static func clip(_ value: String, _ limit: Int = bodyLimit) -> String {
        let text = value.pyWords.joined(separator: " ")
        return text.scalarCount <= limit ? text : text.scalarPrefix(limit - 1) + "…"
    }

    public static func clip(_ value: JSON, _ limit: Int = bodyLimit) -> String { clip(value.pythonStr, limit) }

    public static func homeRelative(_ path: String, home: String) -> String {
        path.replacingOccurrences(of: home, with: "~")
    }

    /// Python Path(cwd).name
    static func pathName(_ path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        if trimmed == "/" { return "" }
        return trimmed.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
    }

    public static func title(_ label: String, _ cwd: String, _ fallback: String) -> String {
        "\(label) · \(cwd.isEmpty ? fallback : pathName(cwd))"
    }

    /// 마크다운 줄 머리(#, -, *, >, 1.)와 강조 기호를 걷어낸다
    static func plain(_ raw: String) -> String {
        var line = raw.pyStrip
        while let first = line.unicodeScalars.first, "#>-*+".unicodeScalars.contains(first), !line.hasPrefix("**") {
            line = String(line.unicodeScalars.dropFirst()).pyStrip
        }
        if let range = line.range(of: ". ") {
            let head = String(line[..<range.lowerBound])
            if head.pyIsDigit { line = String(line[range.upperBound...]) }
        }
        return line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").pyStrip
    }

    /// (줄 번호, 정리한 첫 줄). 코드 블록·표는 건너뛴다. 없으면 (-1, "")
    static func firstLine(_ message: String) -> (Int, String) {
        var inCode = false
        for (index, raw) in message.pyLines.enumerated() {
            let stripped = raw.pyStrip
            if stripped.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || stripped.hasPrefix("|") { continue }
            let line = plain(raw)
            if !line.isEmpty { return (index, line) }
        }
        return (-1, "")
    }

    /// 메시지의 첫 줄. 길면 첫 문장까지, 그래도 길면 자른다
    public static func headline(_ message: String, _ limit: Int = 120) -> String {
        let (_, line) = firstLine(message)
        if line.scalarCount > limit {
            for end in [". ", "다. ", "요. ", "。", "! ", "? "] {
                let cut = line.pyFind(end)
                if cut > 0 && cut < limit {
                    return line.scalarPrefix(cut + end.scalarCount).pyStrip
                }
            }
        }
        return clip(line, limit)
    }

    /// 완료 알림 본문: 첫 줄(요약)을 앞에 두고, 남는 자리에 그 뒤 내용을 이어 붙인다
    public static func summarizeMessage(_ message: String, _ limit: Int = bodyLimit) -> String {
        let (index, _) = firstLine(message)
        if index < 0 { return clip(message, limit) }
        let first = headline(message)
        let remainder = clip(message.pyLines.dropFirst(index + 1).joined(separator: "\n"), limit)
        let room = limit - first.scalarCount - 1
        return first + (!remainder.isEmpty && room > 20 ? "\n" + clip(remainder, room) : "")
    }

    /// 줄바꿈을 살린 전체 내용 (아주 길면 자른다)
    public static func fullText(_ value: String, _ limit: Int = detailLimit) -> String {
        let text = value.pyStrip
        return text.scalarCount <= limit ? text : text.scalarPrefix(limit - 1) + "…"
    }

    static let shellTools: Set<String> = ["bash", "shell", "run_command", "exec_command", "execute_bash"]

    static func commandText(_ toolInput: JSON) -> String {
        let inp = toolInput.object ?? JSONObject()
        let command = [inp["command"], inp["CommandLine"], inp["cmd"]].compactMap { $0 }.first { $0.truthy } ?? toolInput
        if case .array(let items) = command { return items.map { $0.pythonStr }.joined(separator: " ") }
        return command.pythonStr
    }

    /// 승인 요청의 전체 내용: 명령은 그대로, 나머지 도구는 입력 전체(JSON)
    public static func toolDetail(_ tool: String, _ toolInput: JSON) -> String {
        if shellTools.contains(tool.lowercased()) { return fullText("$ " + commandText(toolInput)) }
        return fullText(toolInput.dumps(indent: 2))
    }

    /// (부제목, 본문). Claude Code·Codex 계열 도구 이름 기준
    public static func summarizeTool(_ tool: String, _ toolInput: JSON, _ ctx: Context) -> (String, String) {
        let inp = toolInput.object ?? JSONObject()
        if shellTools.contains(tool.lowercased()) {
            // Claude·Copilot은 description, Codex는 권한 상승 이유(justification)를 함께 보낸다
            let summary = [inp["description"], inp["justification"]].compactMap { $0 }.first { $0.truthy }
            return (summary.map { clip($0, 100) } ?? I18n.t("run_command", ctx), "$ " + clip(commandText(toolInput)))
        }
        if ["Edit", "MultiEdit", "Write", "NotebookEdit", "Read", "apply_patch"].contains(tool) {
            let path = [inp["file_path"], inp["notebook_path"], inp["path"]].compactMap { $0 }.first { $0.truthy }
            let verb = I18n.t(["Read": "read_file", "Write": "write_file"][tool] ?? "edit_file", ctx)
            return (verb, clip(path.map { homeRelative($0.pythonStr, home: ctx.home) } ?? toolInput.dumps()))
        }
        if tool == "WebFetch" { return (I18n.t("web_fetch", ctx), clip(inp["url"] ?? "")) }
        if tool == "WebSearch" { return (I18n.t("web_search", ctx), clip(inp["query"] ?? "")) }
        if tool.hasPrefix("mcp__") {
            // Python: (tool.split("__", 2) + ["", ""])[:3]
            var parts = tool.components(separatedBy: "__")
            if parts.count > 3 { parts = [parts[0], parts[1], parts[2...].joined(separator: "__")] }
            parts += ["", ""]
            return ("MCP \(parts[1]) · \(parts[2])", clip(toolInput.dumps()))
        }
        return (tool, clip(toolInput.dumps()))
    }
}
