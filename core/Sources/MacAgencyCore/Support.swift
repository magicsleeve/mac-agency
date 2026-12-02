import Foundation

/// 메뉴·명령에서 사용자에게 보여 줄 오류 (Python의 ValueError 메시지)
public struct CommandError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Python shlex.quote
func shellQuote(_ text: String) -> String {
    if text.isEmpty { return "''" }
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./-_")
    if text.unicodeScalars.allSatisfy({ safe.contains($0) }) { return text }
    return "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
}

/// Python "%g" % value
func pyG(_ value: Double) -> String { String(format: "%g", value) }

/// Python os.path.getmtime
func modificationTime(_ path: String) -> Double? {
    (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970
}

/// 폴더 안의 파일 이름 (없으면 빈 목록)
func listDirectory(_ path: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
}

extension JSONObject {
    /// Python: data.get(key) or default 같은 접근
    func truthyString(_ key: String) -> String? {
        guard let value = self[key], value.truthy else { return nil }
        return value.pythonStr
    }
}
