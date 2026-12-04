import Foundation

public struct HTTPRequest: Equatable {
    public var method: String
    public var path: String
    public var headers: [String: String] // キーは小文字
    public var body: Data
}

public enum HTTPParseResult: Equatable {
    case incomplete
    case complete(HTTPRequest, consumed: Int)
    case invalid
}

public let httpMaxHeaderBytes = 16 * 1024
public let httpMaxBodyBytes = 1024 * 1024

/// 受信バッファから HTTP/1.x リクエストを1つ取り出す（Content-Length のみ対応）。
public func parseHTTPRequest(_ data: Data) -> HTTPParseResult {
    let bytes = [UInt8](data)
    var headerEnd: Int?
    if bytes.count >= 4 {
        var i = 0
        while i <= bytes.count - 4 {
            if bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10 { headerEnd = i; break }
            i += 1
        }
    }
    guard let he = headerEnd else {
        return bytes.count > httpMaxHeaderBytes ? .invalid : .incomplete
    }
    guard he <= httpMaxHeaderBytes else { return .invalid }
    guard let head = String(bytes: bytes[0..<he], encoding: .utf8) else { return .invalid }
    let lines = head.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count == 3, parts[2].hasPrefix("HTTP/") else { return .invalid }
    var path = String(parts[1])
    if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
    var headers: [String: String] = [:]
    for l in lines.dropFirst() where !l.isEmpty {
        guard let c = l.firstIndex(of: ":") else { return .invalid }
        let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
        let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        headers[k] = v
    }
    var length = 0
    if let cl = headers["content-length"] {
        guard let n = Int(cl), n >= 0, n <= httpMaxBodyBytes else { return .invalid }
        length = n
    }
    let bodyStart = he + 4
    guard bytes.count >= bodyStart + length else { return .incomplete }
    let body = Data(bytes[bodyStart..<(bodyStart + length)])
    return .complete(HTTPRequest(method: String(parts[0]), path: path, headers: headers, body: body),
                     consumed: bodyStart + length)
}

public func buildHTTPResponse(status: Int, contentType: String = "text/plain; charset=utf-8", body: Data = Data()) -> Data {
    let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed"]
    var head = "HTTP/1.1 \(status) \(reasons[status] ?? "Status")\r\n"
    if status != 204 {
        head += "Content-Type: \(contentType)\r\n"
    }
    head += "Content-Length: \(body.count)\r\n"
    head += "Cache-Control: no-store\r\n"
    head += "Connection: close\r\n\r\n"
    var out = Data(head.utf8)
    out.append(body)
    return out
}
