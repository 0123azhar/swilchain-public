// Times retrieval and trace draining on a fixed synthetic corpus through public API that 0.3.0 already had, so that
// `scripts/check.sh bench <base>` can build this same file against two revisions and compare them on one machine.
// Prints "<metric> <seconds>" per line, or FAIL and exit status 1 when a result is wrong.
import Foundation
import SwilChainCore
import SwilChainRAG
import SwilChainStore
import SwilChainTrace

let documents = 800, wordsPerDocument = 120, queries = 300, spans = 20_000

/// Deterministic words, so every run and revision indexes the same text.
struct Words {
    var state: UInt64 = 0x5eed
    static let syllables = ["ka", "lo", "mi", "ter", "an", "sul", "dor", "vi", "pe", "rus", "on", "ga", "fen", "ti", "mar", "zu"]
    static let vocabulary: [String] = {
        var w = Words(state: 42)
        return (0..<600).map { _ in (0..<(2 + w.next(2))).map { _ in syllables[w.next(syllables.count)] }.joined() }
    }()
    mutating func next(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(n))
    }
    mutating func text(_ count: Int) -> String { (0..<count).map { _ in Self.vocabulary[next(Self.vocabulary.count)] }.joined(separator: " ") }
}

/// A 64-dimension hashed bag of words: deterministic, cheap and good enough to rank by meaning in a benchmark.
struct HashEmbedder: Embedder {
    var id: String { "bench-hash-64" }
    func embed(_ text: String, query: Bool) async -> [Float]? {
        var v = [Float](repeating: 0, count: 64)
        for word in text.split(separator: " ") {
            var h: UInt64 = 0xcbf29ce484222325
            for b in word.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            v[Int(h % 64)] += (h >> 63) == 0 ? 1 : -1
        }
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? v.map { $0 / norm } : nil
    }
}

func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
func fail(_ why: String) -> Never { print("FAIL: \(why)"); exit(1) }

/// Indexes the corpus, embeds it and runs the queries. The synchronous index runs on a plain thread, not in a Swift task.
func retrieval() throws -> (index: Double, query: Double) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("swilchain-bench-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("bench.db").path
    let db = SQLiteDatabase(path: { path }) { c in
        guard c.exec(SQLiteRetriever.ddl) else { throw SwilError.runtime(c.errorMessage) }
    }
    let index = SQLiteRetriever(db: db, embedder: { HashEmbedder() })
    var words = Words()
    let clock = ContinuousClock()
    let indexing = try clock.measure {
        for d in 0..<documents {
            _ = try index.upsert(scope: "bench", source: "doc-\(d)", text: words.text(wordsPerDocument), kind: "note", title: "Document \(d)")
        }
        _ = try index.embedPending()                  // upsert may already have embedded them
    }
    var found = 0
    let searching = try clock.measure {
        for _ in 0..<queries { found += try index.search(RetrievalQuery(text: words.text(3), scopes: ["bench"], k: 5)).count }
    }
    guard found >= queries else { fail("retrieval found \(found) passages for \(queries) queries") }
    return (seconds(indexing), seconds(searching))
}

actor Batches { var count = 0; func add() { count += 1 } }

/// Ends `spans` spans on a tracer whose exporter answers at once, then flushes: the time to queue, encode and drain them.
func traceDrain() async throws -> Double {
    let batches = Batches()
    let tracer = OpenTelemetryTracer(serviceName: "bench", batchSize: 64, maxQueue: spans, flushInterval: .seconds(3600)) { _ in await batches.add() }
    let start = ContinuousClock.now
    for i in 0..<spans {
        let id = await tracer.openSpan("tool", "step-\(i % 50)", SpanAttributes(run: i), parent: nil, started: nil)
        await tracer.closeSpan(id, SpanEnd(ok: true))
    }
    try await tracer.flush()
    let elapsed = seconds(start.duration(to: .now))
    let dropped = await tracer.dropped, exported = await batches.count
    guard dropped == 0, exported >= spans / 64 else { fail("trace drain exported \(exported) batches and dropped \(dropped) spans") }
    return elapsed
}

let r = try await withCheckedThrowingContinuation { (done: CheckedContinuation<(index: Double, query: Double), any Error>) in
    Thread.detachNewThread { done.resume(with: Result { try retrieval() }) }
}
let drain = try await traceDrain()
print("retrieval.index \(r.index)\nretrieval.query \(r.query)\ntrace.drain \(drain)")
