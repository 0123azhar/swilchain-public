// A small HTTP/1.1 server for local endpoints (MCP, A2A, OAuth pages): one request per connection, Content-Length bodies of at
// most 1 MB, no chunked encoding. Handlers are pure (HTTPRequest → HTTPResponse), so they are testable without a socket.
import Foundation
@_spi(Internal) import SwilChainCore
import Network
import os

/// One decoded HTTP request to a framework endpoint.
public struct HTTPRequest: Sendable {
    /// Request method, path, decoded query, lowercase header fields and raw entity body.
    public var method: String, path: String, query: [String: String], headers: [String: String], body: Data
    /// Header names are lower case.
    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body
    }
}

/// Status, headers and body returned by an HTTP handler.
public struct HTTPResponse: Sendable {
    /// HTTP status code, response headers and raw body bytes.
    public var status: Int, headers: [String: String], body: Data
    /// Set when the answer comes later (an A2A SendMessage waiting for its turn): called once with the final response.
    public var later: (@Sendable (@escaping @Sendable (HTTPResponse) -> Void) -> Void)?

    /// Creates a response with either an immediate body or a deferred response producer.
    public init(status: Int, headers: [String: String], body: Data, later: (@Sendable (@escaping @Sendable (HTTPResponse) -> Void) -> Void)? = nil) {
        self.status = status; self.headers = headers; self.body = body; self.later = later
    }
    /// Encodes a JSON response with no-store caching and optional additional headers.
    public static func json(_ j: JSON, _ status: Int = 200, _ extra: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "application/json", "Cache-Control": "no-store"].merging(extra) { $1 }, body: Data(j.dump().utf8))
    }
    /// Encodes UTF-8 HTML with a restrictive content security policy.
    public static func html(_ s: String, _ status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
                                               "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"], body: Data(s.utf8))
    }
    /// Returns a temporary redirect to the supplied URL.
    public static func redirect(_ url: String) -> HTTPResponse { HTTPResponse(status: 302, headers: ["Location": url, "Cache-Control": "no-store"], body: Data()) }
    /// 202 with no body: the answer to a JSON-RPC notification.
    public static func accepted() -> HTTPResponse { HTTPResponse(status: 202, headers: [:], body: Data()) }
}

/// A running listener; `cancel()` stops accepting connections.
public final class HTTPListener: Sendable {
    let listener: NWListener
    init(_ listener: NWListener) { self.listener = listener }
    /// The bound TCP port, including the port assigned when listening on port zero.
    public var port: UInt16? { listener.port?.rawValue }

    /// Stops accepting new connections.
    public func cancel() { listener.cancel() }
}

/// Serves one bounded HTTP/1.1 request per connection.
public enum HTTPServer: Sendable {
    /// Maximum accepted request body size in bytes.
    public static let maxBody = 1_048_576
    // Preserve the original ceiling for the request line and headers, including the final CRLF.
    private static let maxHeadBytes = 1_048_576

    /// Headers every answer should carry: no sniffing, no framing (clickjacking), no referrer leaks, HTTPS only.
    @_spi(Internal) public static let secureHeaders = ["X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY", "Referrer-Policy": "no-referrer",
                                       "Strict-Transport-Security": "max-age=31536000", "Cross-Origin-Resource-Policy": "same-origin"]

    @_spi(Internal) public static func form(_ d: Data) -> [String: String] { query(String(decoding: d, as: UTF8.self)) }
    @_spi(Internal) public static func query(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in s.split(separator: "&") {                 // "=x" has an empty name and is dropped, not read as "x"
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            if let k = kv.first, !k.isEmpty { out[k] = kv.count > 1 ? kv[1] : "" }
        }
        return out
    }
    @_spi(Internal) public static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }
    @_spi(Internal) public static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Listen on host:port; each connection that sends no complete request within `idleTimeout` seconds is dropped. Throws the
    /// listener's reason (for example "port 8797 is busy (…)") when it cannot start within 5 s.
    public static func listen(host: String = "127.0.0.1", port: UInt16, queue: DispatchQueue, idleTimeout: Double = 30,
                              answer: @escaping @Sendable (HTTPRequest) -> HTTPResponse) throws -> HTTPListener {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { c in
            c.start(queue: queue)
            let received = OSAllocatedUnfairLock(initialState: false)
            queue.asyncAfter(deadline: .now() + idleTimeout) { if !received.withLock({ $0 }) { c.cancel() } }  // slow or stuck clients cannot hold connections open
            serveConnection(c, Data()) { req in received.withLock { $0 = true }; return answer(req) }
        }
        let ready = DispatchSemaphore(value: 0)                 // thread-bound: listen blocks its caller until the listener is ready (at most 5 s)
        let listenError = OSAllocatedUnfairLock<String?>(initialState: nil)
        listener.stateUpdateHandler = { st in
            switch st {
            case .ready: ready.signal()
            case .failed(let e): listenError.withLock { $0 = "\(e)" }; ready.signal()
            case .waiting(let e): listenError.withLock { $0 = "port \(port) is busy (\(e))" }; ready.signal()
            default: break
            }
        }
        listener.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut { listenError.withLock { $0 = "listener did not start" } }
        if let e = listenError.withLock({ $0 }) {
            listener.cancel()
            throw SwilError.value(e)
        }
        return HTTPListener(listener)
    }

    /// `listen` with an async handler: each request is answered from a task when `respond` returns (through `later`).
    public static func listen(host: String = "127.0.0.1", port: UInt16, queue: DispatchQueue, idleTimeout: Double = 30,
                              respond: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) throws -> HTTPListener {
        try listen(host: host, port: port, queue: queue, idleTimeout: idleTimeout) { req in
            HTTPResponse(status: 200, headers: [:], body: Data()) { done in
                Task {
                    let res = await respond(req)
                    if let later = res.later { later(done) } else { done(res) }
                }
            }
        }
    }

    /// Suspend while Network starts the listener.
    public static func listen(host: String = "127.0.0.1", port: UInt16, queue: DispatchQueue, idleTimeout: Double = 30,
                              respond: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) async throws -> HTTPListener {
        try await Blocking.run { try listen(host: host, port: port, queue: queue, idleTimeout: idleTimeout, respond: respond) }
    }

    /// Read one HTTP/1.1 request with independently bounded headers and body, answer it, close.
    static func serveConnection(_ c: NWConnection, _ buf: Data, _ answer: @escaping @Sendable (HTTPRequest) -> HTTPResponse) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, err in
            var buf = buf
            if let d = data { buf.append(d) }
            if err != nil { c.cancel(); return }
            guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if done || buf.count >= maxHeadBytes { c.cancel() } else { serveConnection(c, buf, answer) }
                return
            }
            guard sep.upperBound <= maxHeadBytes else { c.cancel(); return }
            let head = String(decoding: buf[..<sep.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                if let i = line.firstIndex(of: ":") { headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) }
            }
            guard let need = Int(headers["content-length"] ?? "0"), (0...maxBody).contains(need), headers["transfer-encoding"] == nil else { c.cancel(); return }
            let body = buf[sep.upperBound...]
            if body.count < need {
                if done { c.cancel() } else { serveConnection(c, buf, answer) }
                return
            }
            let parts = (head.first ?? "").split(separator: " ")
            let target = parts.count > 1 ? String(parts[1]) : "/"
            let pq = target.split(separator: "?", maxSplits: 1)
            let req = HTTPRequest(method: parts.first.map(String.init) ?? "GET", path: String(pq.first ?? "/"),
                                  query: pq.count > 1 ? query(String(pq[1])) : [:], headers: headers, body: Data(body.prefix(need)))
            let res = answer(req)
            if let later = res.later { later { var r = $0; r.later = nil; reply(c, r) } } else { reply(c, res) }
        }
    }

    static func reply(_ c: NWConnection, _ res: HTTPResponse) {
        let reason = [200: "OK", 201: "Created", 202: "Accepted", 302: "Found", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 421: "Misdirected Request", 429: "Too Many Requests", 500: "Internal Server Error"][res.status] ?? "OK"
        var out = "HTTP/1.1 \(res.status) \(reason)\r\nContent-Length: \(res.body.count)\r\nConnection: close\r\n"
        for (k, v) in res.headers { out += "\(k): \(v)\r\n" }
        var payload = Data((out + "\r\n").utf8)
        payload.append(res.body)
        c.send(content: payload, completion: .contentProcessed { _ in c.cancel() })
    }
}
