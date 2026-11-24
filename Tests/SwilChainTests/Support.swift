@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainEmbed
import XCTest

/// Base for framework tests: a fresh temporary directory per test, removed afterwards.
class Base: XCTestCase {
    var tmp = ""

    override func setUpWithError() throws {
        tmp = Files.join(NSTemporaryDirectory(), "swilchain-test-\(randomHex(6))")
        try Files.mkdir(tmp)
        tmp = Files.resolve(tmp)
        addTeardownBlock { [tmp] in try FileManager.default.removeItem(atPath: tmp) }
    }
}

/// A value that a test's @Sendable closures (fetchers, transports, nodes, callbacks) update and the test reads afterwards.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withValue(_ edit: (inout T) -> Void) { lock.withLock { edit(&value) } }
    var v: T {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Deterministic stand-in for the Core ML model: one dimension per concept, so synonyms land on the same axis.
struct ConceptEmbedder: Embedder {
    var id = "concept-1"
    static let concepts: [[String]] = [["save", "saving", "persist", "persistence", "progress", "checkpoint"], ["buy", "purchase", "storekit", "payment", "checkout"],
                                       ["crash", "exception", "abort", "fault"], ["wombat"]]
    func embed(_ text: String, query: Bool) -> [Float]? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        var v = ConceptEmbedder.concepts.map { Float(words.intersection($0).count) }
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return nil }
        v = v.map { $0 / norm }
        return v
    }
}
