import ApplicationServices
import Foundation
import Network
import InstranCore

protocol Translator {
    func translate(_ text: String, from: String, to: String) async throws -> String
}

enum TranslateError: Error, LocalizedError {
    case bridgeNotConnected
    case timeout
    case engineUnavailable(String)
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .bridgeNotConnected: return "ブリッジ未接続"
        case .timeout: return "翻訳がタイムアウト"
        case .engineUnavailable(let s): return s
        case .remote(let s): return s
        }
    }
}

// MARK: - Chrome ブリッジ

/// 127.0.0.1:47812 の最小HTTPサーバ。Chrome 上の bridge.html がロングポールでジョブを取りに来る。
final class ChromeBridge: Translator, @unchecked Sendable {
    static let shared = ChromeBridge()
    static let port: UInt16 = 47812
    static let pageURL = "http://127.0.0.1:47812/"

    private struct Job {
        let id: String, text: String, from: String, to: String
        var json: Data {
            let o: [String: String] = ["id": id, "text": text, "from": from, "to": to]
            return (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8)
        }
    }
    private final class Waiter {
        let conn: NWConnection
        var timeout: DispatchWorkItem?
        init(_ c: NWConnection) { conn = c }
    }

    private let q = DispatchQueue(label: "instran.bridge")
    private var listener: NWListener?
    private var queued: [Job] = []
    private var waiters: [Waiter] = []
    private var pending: [String: CheckedContinuation<String, Error>] = [:]
    private var lastPoll: Date = .distantPast
    private(set) var listenError: String?

    /// 最後のポーリングから 30 秒以内なら接続中。
    var isConnected: Bool {
        q.sync { Date().timeIntervalSince(lastPoll) < 30 }
    }

    func start() {
        guard listener == nil else { return } // 何度呼んでもよい（Chrome エンジンを選んだときに起動する）
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] st in
                if case .failed(let e) = st {
                    self?.listenError = "\(e)"
                    Log.write("bridge listener failed: \(e)")
                } else if case .ready = st {
                    self?.listenError = nil
                    Log.write("bridge listening on 127.0.0.1:\(Self.port)")
                }
            }
            l.start(queue: q)
            listener = l
        } catch {
            listenError = "\(error)"
            Log.write("bridge start error: \(error)")
        }
    }

    // MARK: Translator

    func translate(_ text: String, from: String, to: String) async throws -> String {
        let id = UUID().uuidString
        let job = Job(id: id, text: text, from: from, to: to)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            q.async {
                self.pending[id] = cont
                if let w = self.waiters.first {
                    self.waiters.removeFirst()
                    self.send(job: job, to: w)
                } else {
                    self.queued.append(job)
                }
                self.q.asyncAfter(deadline: .now() + 5) {
                    self.queued.removeAll { $0.id == id }
                    if let c = self.pending.removeValue(forKey: id) {
                        c.resume(throwing: self.lastPollAge() < 30 ? TranslateError.timeout : TranslateError.bridgeNotConnected)
                    }
                }
            }
        }
    }

    private func lastPollAge() -> TimeInterval { Date().timeIntervalSince(lastPoll) }

    // MARK: HTTP

    private func accept(_ conn: NWConnection) {
        conn.start(queue: q)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let d = data { buf.append(d) }
            switch parseHTTPRequest(buf) {
            case .complete(let req, _):
                self.handle(req, conn)
            case .invalid:
                self.respond(conn, status: 400)
            case .incomplete:
                if error != nil || isComplete { conn.cancel() } else { self.receive(conn, buffer: buf) }
            }
        }
    }

    private func respond(_ conn: NWConnection, status: Int, contentType: String = "text/plain; charset=utf-8", body: Data = Data()) {
        conn.send(content: buildHTTPResponse(status: status, contentType: contentType, body: body),
                  contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func handle(_ req: HTTPRequest, _ conn: NWConnection) {
        // Host / Origin の検査（他サイトからの書き込み・DNS rebinding 対策）
        if let host = req.headers["host"], host != "127.0.0.1:\(Self.port)" {
            return respond(conn, status: 403)
        }
        if let origin = req.headers["origin"], origin != "http://127.0.0.1:\(Self.port)" {
            return respond(conn, status: 403)
        }
        switch (req.method, req.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            if let d = Self.bridgeHTML() {
                respond(conn, status: 200, contentType: "text/html; charset=utf-8", body: d)
            } else {
                respond(conn, status: 404, body: Data("bridge.html not found".utf8))
            }
        case ("GET", "/next"):
            lastPoll = Date()
            if !queued.isEmpty {
                send(job: queued.removeFirst(), to: Waiter(conn))
            } else {
                let w = Waiter(conn)
                // 古い待機があれば先に 204 で閉じる（同一ブリッジの再ポーリング）
                for old in waiters { old.timeout?.cancel(); respond(old.conn, status: 204) }
                waiters = [w]
                let item = DispatchWorkItem { [weak self, weak w] in
                    guard let self, let w else { return }
                    self.waiters.removeAll { $0 === w }
                    self.lastPoll = Date()
                    self.respond(w.conn, status: 204)
                }
                w.timeout = item
                q.asyncAfter(deadline: .now() + 25, execute: item)
                conn.stateUpdateHandler = { [weak self, weak w] st in
                    switch st {
                    case .failed, .cancelled:
                        self?.q.async {
                            guard let w else { return }
                            w.timeout?.cancel()
                            self?.waiters.removeAll { $0 === w }
                        }
                    default: break
                    }
                }
            }
        case ("POST", "/result"):
            guard let o = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                  let id = o["id"] as? String else { return respond(conn, status: 400) }
            if let cont = pending.removeValue(forKey: id) {
                if let t = o["text"] as? String { cont.resume(returning: t) }
                else { cont.resume(throwing: TranslateError.remote((o["error"] as? String) ?? "unknown")) }
            }
            respond(conn, status: 200, body: Data("ok".utf8))
        case ("GET", "/status"):
            let o: [String: Any] = ["bridgeConnected": lastPollAge() < 30, "lastPollAgeSec": Int(min(lastPollAge(), 99999)),
                                    "eventTap": AutoWriter.shared.isTapActive, "axTrusted": AXIsProcessTrusted()]
            respond(conn, status: 200, contentType: "application/json", body: (try? JSONSerialization.data(withJSONObject: o)) ?? Data())
        case ("POST", "/selftest") where req.headers["origin"] == nil:
            // 動作確認用（ブラウザからは呼べない＝Origin付きは上で拒否 or ここに来ない）
            guard let o = try? JSONSerialization.jsonObject(with: req.body) as? [String: String],
                  let text = o["text"] else { return respond(conn, status: 400) }
            let from = o["from"] ?? "ja", to = o["to"] ?? "en"
            Task {
                let t0 = Date()
                var out: [String: Any]
                do { out = ["text": try await TranslationService.shared.translate(text, from: from, to: to)] }
                catch { out = ["error": error.localizedDescription] }
                out["ms"] = Int(Date().timeIntervalSince(t0) * 1000)
                self.q.async { self.respond(conn, status: 200, contentType: "application/json; charset=utf-8",
                                            body: (try? JSONSerialization.data(withJSONObject: out)) ?? Data()) }
            }
        default:
            respond(conn, status: 404)
        }
    }

    private func send(job: Job, to w: Waiter) {
        w.timeout?.cancel()
        waiters.removeAll { $0 === w }
        respond(w.conn, status: 200, contentType: "application/json; charset=utf-8", body: job.json)
    }

    static func bridgeHTML() -> Data? {
        var candidates: [URL] = []
        if let u = Bundle.main.url(forResource: "bridge", withExtension: "html") { candidates.append(u) }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/bridge.html"))
        for u in candidates { if let d = try? Data(contentsOf: u) { return d } }
        return nil
    }
}

