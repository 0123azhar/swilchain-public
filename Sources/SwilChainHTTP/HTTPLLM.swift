// Raw completion clients are opt-in framework values.
import Foundation
import Security
@_spi(Internal) import SwilChainCore

/// An HTTP model adapter for Anthropic Messages and OpenAI-compatible Chat Completions.
///
/// An answer that a request limits with `outputSchema` arrives as a ``ContentPart/json(_:)`` part. The schema is sent in the form
/// that providers enforce: objects allow no other keys, and for OpenAI an optional property is required and may be null. A dictionary
/// has no such form, because its keys are not known beforehand.
///
/// Anthropic wants a limit for the output of every request, which includes the model's thinking. A request without `maxTokens` asks
/// for 64,000 tokens there, and for 16,000 with models before Claude 4.5 and models of others. A reply that reaches the limit inside a
/// tool call throws `SwilError.runtime`, since the same request would end the same way. A conversation that opens with an answer gets
/// the user message "…" in front, since Anthropic refuses it otherwise.
///
/// For the Claude models the adapter also does what they need to work well as agents, and leaves out what they refuse:
/// - Their signed reasoning goes back with the answer it belongs to (``Message/provider``). When the conversation before it was changed,
///   Anthropic refuses it; then the request is sent once more without it.
/// - The results of all calls of one reply go back in one message, failed ones marked (``Message/isError``).
/// - What the next step or question sends again is marked for the prompt cache.
/// - A model that does not let itself be made to call a tool is asked to, so `ToolChoice.required` and `.tool` are no guarantee there.
///   A temperature goes only to models that take one.
///
/// A failure says what the provider said: status, kind of error, its message and how long to wait. The message is left out when it can
/// repeat a credential.
public struct HTTPLLM: LLM {
    /// Selects the request and streaming response format.
    public enum API: String, Sendable {
        /// Anthropic Messages request and event format.
        case anthropic
        /// OpenAI-compatible Chat Completions request and event format.
        case openAI
    }

    /// USD per million tokens. Input counts include cache reads and writes.
    public struct Rates: Sendable {
        let input, output, cached, cacheWrite, hourWrite: Double
        /// Defines prices in US dollars per million tokens by usage category.
        public init(input: Double, output: Double, cached: Double, cacheWrite: Double? = nil, hourWrite: Double? = nil) {
            self.input = input
            self.output = output
            self.cached = cached
            self.cacheWrite = cacheWrite ?? input
            self.hourWrite = hourWrite ?? cacheWrite ?? input
        }
    }

    static let anthropicMaxTokens = 16_000
    let api: API
    let model: String
    let endpoint: URL
    private let credential: (@Sendable () throws -> String)?
    let rates: @Sendable (String) -> Rates?
    private let session: URLSession
    public var id: String { "\(api.rawValue):\(model)" }

    /// Supply the full messages or chat/completions URL. Omit the account for keyless local servers.
    public init(api: API, model: String, endpoint: URL, keychainAccount: String? = nil,
                keychainService: String = "SwilChain", rates: @escaping @Sendable (String) -> Rates? = { _ in nil }) {
        self.init(api: api, model: model, endpoint: endpoint, configuration: .ephemeral, rates: rates,
                  credential: keychainAccount.map { account in
            { @Sendable in
                let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService,
                    kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
                var result: CFTypeRef?
                guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                      let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
                else { throw SwilError.value("Keychain credential unavailable") }
                return key
            }
        })
    }

    /// A Claude model at Anthropic, for instance `HTTPLLM.claude("claude-opus-5-6")`. The API key is read from the Keychain entry with this account.
    public static func claude(_ model: String, keychainAccount: String = "anthropic", rates: @escaping @Sendable (String) -> Rates? = { _ in nil }) -> HTTPLLM {
        HTTPLLM(api: .anthropic, model: model, endpoint: URL(string: "https://api.anthropic.com/v1/messages")!, keychainAccount: keychainAccount, rates: rates)
    }

    /// A model on this Mac or in your network, from a server that speaks the OpenAI format: Ollama (its address is the default), LM Studio, llama.cpp, vLLM.
    public static func local(_ model: String, server: URL = URL(string: "http://localhost:11434")!) -> HTTPLLM {
        HTTPLLM(api: .openAI, model: model, endpoint: server.appendingPathComponent("v1/chat/completions"))
    }

    @_spi(Internal) public init(api: API, model: String, endpoint: URL, configuration: URLSessionConfiguration,
                 rates: @escaping @Sendable (String) -> Rates?, credential: (@Sendable () throws -> String)?) {
        self.api = api
        self.model = model
        self.endpoint = endpoint
        self.rates = rates
        self.credential = credential
        self.session = URLSession(configuration: configuration)
    }

    /// Collects the provider stream into one final completion.
    public func complete(_ request: CompletionRequest) async throws -> Completion {
        for try await event in stream(request) {
            if case .done(let result) = event { return result }
        }
        try Task.checkCancellation()
        throw SwilError.transport("Incomplete completion stream")
    }

    /// Streams text and tool argument fragments, usage, and the assembled completion.
    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<CompletionEvent, Error> {
        AsyncThrowingStream { continuation in
            let worker = Task {
                do {
                    var post = URLRequest(url: endpoint)
                    post.httpMethod = "POST"
                    post.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    post.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if api == .anthropic { post.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
                    let key = try credential?()
                    if let key {
                        post.setValue(api == .anthropic ? key : "Bearer " + key,
                                      forHTTPHeaderField: api == .anthropic ? "x-api-key" : "Authorization")
                    }
                    let sent = try body(request)
                    post.httpBody = Data(sent.dump().utf8)
                    var (bytes, http) = try await open(post)
                    // Reasoning is signed for the conversation that it was part of. No code of the answer names this reason, so any 400 is tried once without it.
                    if http.statusCode == 400, let plain = try? body(request, reasoning: false), plain != sent {
                        bytes.task.cancel()
                        post.httpBody = Data(plain.dump().utf8)
                        (bytes, http) = try await open(post)
                    }
                    let task = bytes.task
                    defer { task.cancel() }
                    guard (200..<300).contains(http.statusCode) else { throw SwilError.transport(try await Self.failure(http, bytes, secret: key)) }
                    var state = CompletionFrames(adapter: self, request: request, secret: key)
                    var payload: [String] = []
                    var buffer = [UInt8]()
                    var afterCR = false
                    for try await byte in bytes {
                        if byte == 10 && afterCR { afterCR = false; continue }
                        afterCR = byte == 13
                        guard afterCR || byte == 10 else { buffer.append(byte); continue }
                        try Task.checkCancellation()
                        guard let line = String(bytes: buffer, encoding: .utf8) else {
                            throw SwilError.transport("Invalid completion encoding")
                        }
                        buffer.removeAll(keepingCapacity: true)
                        if line.isEmpty {
                            guard !payload.isEmpty else { continue }
                            let finished = try state.consume(payload.joined(separator: "\n"), continuation)
                            payload.removeAll(keepingCapacity: true)
                            if finished { continuation.finish(); return }
                        } else if line == "data" || line.hasPrefix("data:") {
                            let value = line.dropFirst(5)
                            payload.append(String(value.first == " " ? value.dropFirst() : value))
                        }
                    }
                    throw SwilError.transport("Incomplete completion stream")
                } catch let error as SwilError { continuation.finish(throwing: error) }
                catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : SwilError.transport("Completion transport failed"))
                }
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
    }

    private func open(_ post: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: post, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { bytes.task.cancel(); throw SwilError.transport("Invalid HTTP response") }
        return (bytes, http)
    }

    /// "Completion HTTP 429: rate_limit_error: … (retry after 20 s)". `RetryPolicy` reads the status and the wait from it.
    private static func failure(_ http: HTTPURLResponse, _ bytes: URLSession.AsyncBytes, secret: String?) async throws -> String {
        var body = [UInt8]()
        do { for try await byte in bytes.prefix(1 << 16) { body.append(byte) } } catch { try Task.checkCancellation() }       // the status alone says enough
        let why = reason(JSON.parse(String(decoding: body, as: UTF8.self)) ?? .null, secret: secret, signIn: [401, 403].contains(http.statusCode))
        let wait = http.value(forHTTPHeaderField: "retry-after").flatMap(Int.init).map { " (retry after \(max(0, $0)) s)" } ?? ""
        return "Completion HTTP \(http.statusCode)" + (why.isEmpty ? "" : ": " + why) + wait
    }

    /// The kind of an error and its message, in one line. What is said about a sign-in often repeats a part of the key, so only the kind is kept of that.
    static func reason(_ body: JSON, secret: String?, signIn: Bool = false) -> String {
        func line(_ text: String, _ most: Int) -> String {
            let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard secret.map({ $0.isEmpty || !words.contains($0) }) ?? true else { return "" }
            return words.count > most ? String(words.prefix(most)) + "…" : words
        }
        let error = body["error"], kind = line(error["type"].str ?? error["code"].s, 60), code = line(error["details"]["error_code"].str ?? error["code"].s, 60)
        let message = signIn ? "" : Redactor.standard.redact(line(error["message"].str ?? error.s, 300))
        return [kind + (code.isEmpty || code == kind ? "" : " (\(code))"), message].filter { !$0.isEmpty }.joined(separator: ": ")
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
