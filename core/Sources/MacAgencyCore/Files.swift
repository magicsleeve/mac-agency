import CryptoKit
import Foundation

enum Files {
    /// 같은 폴더에 임시 파일로 쓰고 이름을 바꾼다 (읽는 쪽이 반쯤 쓴 파일을 보지 않게)
    static func atomicWrite(_ path: String, _ content: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8))")
        do {
            try Data(content.utf8).write(to: temporary)
            if rename(temporary.path, path) != 0 { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    static func remove(_ path: String) { unlink(path) }

    private static let lockDepthKey = "macagency.state-lock-depth"

    /// 상태 폴더의 읽고-고쳐-쓰기 구간(세션 기록·고정·실행 기록)을 프로세스 사이에서 막는다.
    /// 훅·MCP 서버·메뉴 막대 앱·CLI가 같은 파일을 고쳐 쓰므로, 막지 않으면 나중에 쓴 쪽이 먼저 쓴 변경을 지운다.
    /// <상태 폴더>/.lock에 flock을 건다. 같은 스레드에서 다시 들어와도 된다(Pins.remove → Sessions.clearProgress).
    /// 잠금 파일을 열지 못하면 잠금 없이 한다
    @discardableResult
    static func locked<T>(_ ctx: Context, _ body: () throws -> T) rethrows -> T {
        let thread = Thread.current.threadDictionary
        let depth = thread[lockDepthKey] as? Int ?? 0
        thread[lockDepthKey] = depth + 1
        defer { thread[lockDepthKey] = depth == 0 ? nil : depth }
        if depth > 0 { return try body() }
        try? FileManager.default.createDirectory(atPath: ctx.stateHome, withIntermediateDirectories: true)
        let fd = open(ctx.stateHome + "/.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return try body() }
        defer { close(fd) }  // 닫으면 잠금도 풀린다
        while flock(fd, LOCK_EX) != 0 && errno == EINTR {}
        return try body()
    }

    static func readJSON(_ path: String) -> JSON? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSON.parse(data)
    }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    static func size(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
    }

    /// 파일 끝 maxBytes만 읽어 줄로 나눈다 (Python: seek(-n) 후 decode("utf-8", "replace").splitlines())
    static func tailLines(_ path: String, maxBytes: Int) -> [String]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self).pyLines
    }

    static func sha1Hex(_ text: String) -> String {
        Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func newID() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    static var now: Double { Date().timeIntervalSince1970 }
}
