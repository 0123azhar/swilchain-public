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
/// for 16,000 tokens there. A reply that reaches the limit inside a tool call throws `SwilError.runtime`, since the same request would
/// end the same way. A conversation that opens with an answer gets the user message "…" in front, since Anthropic refuses it otherwise.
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
                    post.httpBody = Data(try body(request).dump().utf8)
                    if api == .anthropic { post.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
                    if let key = try credential?() {
                        post.setValue(api == .anthropic ? key : "Bearer " + key,
                                      forHTTPHeaderField: api == .anthropic ? "x-api-key" : "Authorization")
                    }
                    let (bytes, response) = try await session.bytes(for: post, delegate: NoRedirect())
                    defer { bytes.task.cancel() }
                    guard let http = response as? HTTPURLResponse else { throw SwilError.transport("Invalid HTTP response") }
                    guard (200..<300).contains(http.statusCode) else { throw SwilError.transport("Completion HTTP \(http.statusCode)") }
                    var state = CompletionFrames(adapter: self, request: request)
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
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
