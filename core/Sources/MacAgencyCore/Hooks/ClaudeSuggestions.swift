import Foundation

/// Claude Code가 승인 요청에 담아 주는 `permission_suggestions`에서 [항상 허용]·[편집 자동 허용]으로 돌려줄 것을 고른다.
/// 저장과 다음 호출의 판정은 Claude Code가 한다. 실제 제안(2.1.355):
///   일반 명령은 addRules(`cargo test *`, localSettings), 파일 쓰기는 setMode acceptEdits(session)만,
///   mkdir·touch는 setMode + addDirectories(session). 그대로 돌려주면 세션이 편집 자동 허용 모드로 바뀐다.
struct ClaudeSuggestions {
    /// 앞부분 일치로 열면 위험한 명령. 명령 전체와 정확히 같은 규칙만 [항상 허용]으로 둔다 (페르소나 앱과 같은 목록)
    static let narrowCommands: [[String]] = """
        rm rmdir mv cp dd chmod chown kill pkill killall sudo su
        curl wget ssh scp rsync docker kubectl
        python python3 node deno bun ruby perl bash sh zsh npx uvx
        eval exec xargs env open osascript security
        """.split(whereSeparator: \.isWhitespace).map { [String($0)] }
        + ["push", "reset", "clean", "checkout", "restore", "rebase", "branch", "tag", "stash", "remote", "config"].map { ["git", $0] }

    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    /// [항상 허용]으로 돌려줄 addRules. 비어 있으면 버튼을 두지 않는다
    let rules: [JSON]
    /// 파일 수정 요청에 편집 자동 허용 모드가 제안됐다 (addRules가 있으면 그것을 쓴다)
    let acceptEdits: Bool

    init(_ payload: JSONObject) {
        let suggestions = payload["permission_suggestions"]?.array ?? []
        let adding = suggestions.filter {
            $0["type"]?.string == "addRules" && $0["behavior"]?.string == "allow" && !($0["rules"]?.array ?? []).isEmpty
        }
        let tooBroad = adding.contains { ($0["rules"]?.array ?? []).contains(where: Self.isTooBroad) }
        rules = tooBroad ? [] : adding.compactMap { suggestion in
            guard var kept = suggestion.object else { return nil }
            // 세션용 제안을 파일에 저장하면 더 오래 남으므로 그대로 두고, 나머지는 이 폴더(localSettings)로 맞춘다
            if kept["destination"]?.string != "session" { kept["destination"] = "localSettings" }
            return .object(kept)
        }
        acceptEdits = adding.isEmpty && Self.editTools.contains(payload["tool_name"]?.string ?? "")
            && suggestions.contains { $0["type"]?.string == "setMode" && $0["mode"]?.string == "acceptEdits" }
    }

    /// 편집 자동 허용으로 돌려줄 것. 폴더 추가(addDirectories)는 보내지 않는다
    static let acceptEditsUpdate: JSON = [["type": "setMode", "mode": "acceptEdits", "destination": "session"]]

    /// 저장될 규칙과 위치: "Bash(cargo test *) · 이 폴더에 저장"
    func rulesText(_ ctx: Context) -> String {
        rules.map { suggestion in
            let names = (suggestion["rules"]?.array ?? []).map { rule -> String in
                let tool = rule["toolName"]?.string ?? ""
                guard let content = rule["ruleContent"]?.string, !content.isEmpty else { return tool }
                return "\(tool)(\(content))"
            }
            let place = suggestion["destination"]?.string == "session" ? "rule_for_session" : "rule_for_folder"
            return names.joined(separator: ", ") + " · " + I18n.t(place, ctx)
        }.joined(separator: " / ")
    }

    /// 위험한 명령을 앞부분 일치로 여는 Bash 규칙인지 (`git push *`, `git push:*`, 더 넓은 `git *`, Bash 전체)
    static func isTooBroad(_ rule: JSON) -> Bool {
        guard let tool = rule["toolName"]?.string, !tool.isEmpty else { return true }  // 모르는 형식
        guard tool == "Bash" else { return false }
        guard let content = rule["ruleContent"]?.string?.trimmingCharacters(in: .whitespaces), !content.isEmpty else { return true }
        let prefix: String
        if content.hasSuffix(":*") {
            prefix = content.dropLast(2) + " "
        } else if let star = wildcard(content) {
            prefix = String(content[..<star])
        } else {
            return false  // 명령 전체와 같을 때만 통한다
        }
        // 이은 명령·치환이 든 앞부분은 어떤 명령을 여는지 가릴 수 없다
        if prefix.contains(where: { "&|;$`\n".contains($0) }) { return true }
        let partial = !(prefix.last?.isWhitespace ?? false)  // `git pus*`처럼 단어 중간에서 끊겼다
        var words = prefix.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, first.contains("="), !first.hasPrefix("=") { words.removeFirst() }  // 환경 변수 지정
        guard let command = words.first else { return true }
        words[0] = command.split(separator: "/").last.map(String.init) ?? command  // /usr/bin/python3
        if words[0] == "git" && words.count > 1 && words[1].hasPrefix("-") { return true }  // git -C <폴더> push
        return narrowCommands.contains { entry in
            let count = min(words.count, entry.count)
            for index in 0..<count where words[index] != entry[index] {
                guard partial && index == words.count - 1 && entry[index].hasPrefix(words[index]) else { return false }
            }
            return true
        }
    }

    /// 이스케이프(`\*`)하지 않은 첫 `*`
    private static func wildcard(_ text: String) -> String.Index? {
        var escaped = false
        for index in text.indices {
            if escaped { escaped = false } else if text[index] == "\\" { escaped = true } else if text[index] == "*" { return index }
        }
        return nil
    }
}
