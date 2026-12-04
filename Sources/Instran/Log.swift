import Foundation

/// ~/Library/Logs/Instran.log。本文は記録しない（方向・文字数・所要ms・経路のみ）。
enum Log {
    private static let queue = DispatchQueue(label: "instran.log")
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Instran.log")
    private static let fmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f
    }()

    static func write(_ message: String) {
        queue.async {
            let line = "\(fmt.string(from: Date())) \(message)\n"
            let data = Data(line.utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url)
            }
        }
    }

    /// 翻訳1件の記録。path は "AX" / "clipboard" / "hover-ax" / "hover-ocr" など。
    static func translation(direction: String, chars: Int, ms: Int, path: String, note: String = "") {
        write("translate \(direction) chars=\(chars) ms=\(ms) path=\(path)\(note.isEmpty ? "" : " " + note)")
    }
}
