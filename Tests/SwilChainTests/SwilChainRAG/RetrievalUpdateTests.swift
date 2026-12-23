// SQLiteRetriever over a small fixed corpus: expected rankings, keyword fallback, scopes, expiry and citations that survive a
// reopen; and vectors across updates: an embedding paused between the commit and its vector write (before the embedder is
// looked up, or inside the embed call) while the same document is updated or removed, a model change during that pause,
// passages the model cannot embed and what embedPending's count means.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainRAG
import XCTest

/// Holds the first `hold()` after `arm()` until `release` is signalled; `entered` is signalled when it holds.
private final class Gate: @unchecked Sendable {    // unchecked: the flag is locked and semaphores are thread-safe
    private let armed = Locked(false)
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    func arm() { armed.v = true }
    func hold() {
        var held = false
        armed.withValue { held = $0; $0 = false }
        guard held else { return }
        entered.signal()
        _ = release.wait(timeout: .now() + 10)
    }
}

/// ConceptEmbedder's vectors under `id`; a text containing "unembeddable" has none. A passage embedding first passes `gate`.
private struct PausingEmbedder: Embedder {
    var id = "concept-1"
    var gate: Gate?
    func embed(_ text: String, query: Bool) -> [Float]? {
        if !query { gate?.hold() }
        return text.contains("unembeddable") ? nil : ConceptEmbedder().embed(text, query: query)
    }
}

/// ConceptEmbedder's vectors under "concept-1", counting each call.
private final class CountingEmbedder: Embedder {
    let id = "concept-1", calls = Locked(0)
    func embed(_ text: String, query: Bool) -> [Float]? {
        calls.withValue { $0 += 1 }
        return ConceptEmbedder().embed(text, query: query)
    }
}

final class RetrievalUpdateTests: Base {
    /// The corpus: sources in insertion order, so document ids 1...5.
    static let corpus: [(scope: String, source: String, kind: String, text: String)] = [
        ("app", "docs/save.md", "doc", "# Saving\n\nThe game writes a checkpoint after each level."),
        ("app", "docs/shop.md", "doc", "# Shop\n\nPlayers buy coins at checkout with StoreKit."),
        ("app", "docs/crash.md", "doc", "# Crashes\n\nA crash on launch means the save file is corrupt."),
        ("other", "docs/wombat.md", "doc", "# Wombat\n\nThe wombat guards its burrow."),
        ("app", "guide/persist.md", "guide", "# Persistence\n\nPersist progress before a purchase."),
    ]

    func open(_ name: String, chunker: any TextChunker = MarkdownChunker(),
              embedder: @escaping @Sendable () -> (any Embedder)?) -> (SQLiteDatabase, SQLiteRetriever) {
        let db = SQLiteDatabase(path: { [tmp] in Files.join(tmp, name) }) { c in
            guard c.exec(SQLiteRetriever.ddl) else { throw SwilError.runtime(c.errorMessage) }
        }
        return (db, SQLiteRetriever(db: db, embedder: embedder, minSimilarity: { 0.5 }, chunker: chunker))
    }

    /// Each stored vector as "<source> <model> current|stale": current when it is the fake embedding of its passage's text now.
    func vectors(_ db: SQLiteDatabase) throws -> [String] {
        var vecs: [Int: [Float]] = [:]
        try db.blobScan("SELECT chunk, vec FROM rag_vec", []) { chunk, b in
            vecs[chunk] = (0..<b.count / 4).map { b.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }
        }
        return try db.q("SELECT v.chunk, v.model, d.source, f.text FROM rag_vec v LEFT JOIN rag_fts f ON f.rowid=v.chunk LEFT JOIN rag_docs d ON d.id=f.doc_id")
            .map { r in "\(r["source"].s) \(r["model"].s) \(vecs[r["chunk"].int] == ConceptEmbedder().embed(r["text"].s, query: false) ? "current" : "stale")" }
            .sorted()
    }

    func testTheCorpusRanksAsExpectedAndItsCitationsSurviveAReopen() throws {
        let (_, rag) = open("corpus.db") { PausingEmbedder() }
        for d in Self.corpus { _ = try rag.upsert(scope: d.scope, source: d.source, text: d.text, kind: d.kind) }
        func ranked(_ hits: [Document]) -> [String] { hits.map { "\($0.id) \($0.source)" } }
        let app = ["app"]
        // Keyword (BM25), meaning (cosine ≥ 0.5) and fused, per query.
        XCTAssertEqual(ranked(try rag.keyword.search(RetrievalQuery(text: "checkpoint", scopes: app))), ["1 docs/save.md"])
        XCTAssertEqual(ranked(try rag.vectors.search(RetrievalQuery(text: "checkpoint", scopes: app))),
                       ["1 docs/save.md", "5 guide/persist.md", "3 docs/crash.md"])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "checkpoint", scopes: app))),
                       ["1 docs/save.md", "5 guide/persist.md", "3 docs/crash.md"])
        XCTAssertEqual(ranked(try rag.keyword.search(RetrievalQuery(text: "persist progress", scopes: app))), ["5 guide/persist.md"])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "persist progress", scopes: app))),
                       ["5 guide/persist.md", "1 docs/save.md", "3 docs/crash.md"])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "payment", scopes: app))), ["2 docs/shop.md"])        // meaning only
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "crash save", scopes: app, k: 2))), ["3 docs/crash.md", "1 docs/save.md"])
        let fused = try rag.search(RetrievalQuery(text: "persist progress", scopes: app))
        XCTAssertEqual(fused.map { ($0.score * 1000).rounded() / 1000 }, [3.252, 1.639, 1.587])                  // 100 × Σ 1 / (60 + rank)
        XCTAssertEqual(fused.map { $0.similarity.map { ($0 * 1000).rounded() / 1000 } }, [0.949, 1, 0.707])
        // Scopes and kinds: a search sees only what it names, by keyword and by meaning.
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "wombat", scopes: app))), [])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "wombat", scopes: ["other"]))), ["4 docs/wombat.md"])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "checkpoint", scopes: ["other"]))), [])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "checkpoint", scopes: app, kinds: ["guide"]))), ["5 guide/persist.md"])
        // Citations: the same ids, order and answer after reopening the file, and after updating a document in place.
        let answer = RetrievalEval.answer(query: "checkpoint", scope: "app", hits: try rag.search(RetrievalQuery(text: "checkpoint", scopes: app)))
        let (_, reopened) = open("corpus.db") { PausingEmbedder() }
        XCTAssertEqual(RetrievalEval.answer(query: "checkpoint", scope: "app", hits: try reopened.search(RetrievalQuery(text: "checkpoint", scopes: app))), answer)
        XCTAssertEqual(answer["sources"].arr.first?.s.hasPrefix("[1] docs/save.md (doc, app, rev -, retrieved "), true)
        XCTAssertEqual(try reopened.upsert(scope: "app", source: "docs/save.md", text: "# Saving\n\nThe game writes a checkpoint at each door.", kind: "doc"),
                       .updated(1))
        XCTAssertEqual(ranked(try reopened.search(RetrievalQuery(text: "checkpoint", scopes: app))).first, "1 docs/save.md")
        // Keyword fallback: without a model, with semantic off, and with a model whose vectors are not stored yet.
        let (_, plain) = open("corpus.db") { nil }
        XCTAssertEqual(ranked(try plain.search(RetrievalQuery(text: "persist progress", scopes: app))), ["5 guide/persist.md"])
        XCTAssertEqual(ranked(try rag.search(RetrievalQuery(text: "payment", scopes: app, semantic: false))), [])
        let (_, newModel) = open("corpus.db") { PausingEmbedder(id: "concept-2") }
        XCTAssertEqual(ranked(try newModel.search(RetrievalQuery(text: "persist progress", scopes: app))), ["5 guide/persist.md"])
        XCTAssertEqual(try newModel.embedPending(limit: 2), 2)
        XCTAssertEqual(try newModel.embedPending(), 3)
        XCTAssertEqual(try newModel.embedPending(), 0)
        XCTAssertEqual(ranked(try newModel.search(RetrievalQuery(text: "persist progress", scopes: app))),
                       ["5 guide/persist.md", "1 docs/save.md", "3 docs/crash.md"])
    }

    func testExpiredDocumentsAreHiddenUntilRefreshed() throws {
        let (_, rag) = open("expiry.db") { nil }
        XCTAssertEqual(try rag.upsert(scope: "app", source: "docs/old.md", text: "checkpoint rules", kind: "doc", ttlDays: -1), .added(1))
        _ = try rag.upsert(scope: "app", source: "docs/new.md", text: "checkpoint notes", kind: "doc", ttlDays: 1)
        let q = RetrievalQuery(text: "checkpoint", scopes: ["app"])
        XCTAssertEqual(try rag.search(q).map(\.source), ["docs/new.md"])                                   // past its expiry: hidden
        var stale = q
        stale.includeStale = true
        XCTAssertEqual(try rag.search(stale).filter(\.stale).map(\.source), ["docs/old.md"])
        XCTAssertEqual(try rag.markExpired(scope: "other"), 0)
        XCTAssertEqual(try rag.markExpired(scope: "app"), 1)
        XCTAssertEqual(try rag.markExpired(scope: "app"), 0)
        XCTAssertEqual(try rag.upsert(scope: "app", source: "docs/old.md", text: "checkpoint rules", kind: "doc"), .unchanged(1))   // no ttl: no expiry
        XCTAssertEqual(try rag.search(q).map(\.source).sorted(), ["docs/new.md", "docs/old.md"])
    }

    /// The limit counts eligible passages: documents that expired or were marked stale used to fill it, and the current one that
    /// matches was never found.
    func testExpiredDocumentsDoNotCrowdOutACurrentMatch() throws {
        let (_, rag) = open("crowd.db") { PausingEmbedder() }
        for i in 0..<25 {
            _ = try rag.upsert(scope: "app", source: "docs/old\(i).md", text: "checkpoint checkpoint checkpoint", kind: "doc", ttlDays: -1)
            if i == 12 { XCTAssertEqual(try rag.markExpired(scope: "app"), 13) }               // half of them marked, the others only past their expiry
        }
        _ = try rag.upsert(scope: "app", source: "docs/current.md", text: "Notes on where a checkpoint is written, and on much else.", kind: "doc", ttlDays: 1)
        let q = RetrievalQuery(text: "checkpoint", scopes: ["app"])
        XCTAssertEqual(try rag.keyword.search(q).map(\.source), ["docs/current.md"])
        XCTAssertEqual(try rag.vectors.search(q).map(\.source), ["docs/current.md"])
        XCTAssertEqual(try rag.search(q).map(\.source), ["docs/current.md"])
        var all = q
        all.includeStale = true
        XCTAssertEqual(try rag.keyword.search(all).filter(\.stale).count, 5)
        XCTAssertEqual(try rag.vectors.search(all).count, 5)
    }

    /// The query is split into words by Unicode's idea of a letter, as the index is.
    func testAWordOfAnyScriptIsFound() throws {
        let (_, rag) = open("languages.db") { nil }
        let texts = ["de": "Unsere Öffnungszeiten: täglich ab neun.", "fr": "Le café ferme tôt.", "ru": "Срок доставки три дня.", "el": "Η παράδοση διαρκεί δύο μέρες."]
        for (name, text) in texts { _ = try rag.upsert(scope: "app", source: name, text: text, kind: "doc") }
        for (word, name) in [("Öffnungszeiten", "de"), ("Wie sind die öffnungszeiten?", "de"), ("café", "fr"), ("cafe\u{301}", "fr"), ("доставки", "ru"),
                             ("παράδοση", "el")] {
            XCTAssertEqual(try rag.search(RetrievalQuery(text: word, scopes: ["app"])).map(\.source), [name], word)
        }
    }

    /// "SwiftUIの使い方" is one run of letters, and what is written about SwiftUI holds only a part of it.
    func testAWordInsideTextWithoutSpacesIsFound() throws {
        let (_, rag) = open("mixed.db") { nil }
        for (name, text) in ["ui": "SwiftUI redraws a view when its state changes.", "db": "SQLite writes in a transaction.", "ios": "A widget on iOS gets a timeline.",
                             "ko": "배송은 사흘 걸립니다."] { _ = try rag.upsert(scope: "app", source: name, text: text, kind: "doc") }
        let names = (1...13).map { "Name\($0)と" }.joined(separator: " ")                    // a search takes a limited number of words
        for (question, name) in [("SwiftUIの使い方を教えて", "ui"), ("SwiftUI①", "ui"), (names + " SwiftUIの使い方", "ui"), ("SwiftUI는 무엇인가요", "ui"), ("用SwiftUI写界面", "ui"), ("如何优化SQLite查询", "db"), ("iOSで画面を更新する", "ios"),
                                 ("배송은", "ko"), ("배송은".decomposedStringWithCanonicalMapping, "ko")] {
            XCTAssertEqual(try rag.search(RetrievalQuery(text: question, scopes: ["app"])).map(\.source), [name], question)
        }
    }

    func testAnEmbeddingPausedAfterItsCommitNeverStoresAVectorForTextItsPassageNoLongerHas() throws {
        for pause in ["before the embedder is looked up", "inside the embed call"] {
            for change in ["update", "remove, then add another"] {
                let label = "\(pause); \(change)", gate = Gate(), lookup = pause.hasPrefix("before")
                let (db, rag) = open("race-\(lookup)-\(change.count).db") {
                    if lookup { gate.hold() }
                    return PausingEmbedder(gate: lookup ? nil : gate)
                }
                gate.arm()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    _ = try? rag.upsert(scope: "app", source: "docs/a.md", text: "# A\n\nThe game writes a checkpoint.", kind: "doc")
                    done.signal()
                }
                XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success, label)              // committed, vector not written
                let source = change == "update" ? "docs/a.md" : "docs/b.md"
                if change == "update" {
                    XCTAssertEqual(try rag.upsert(scope: "app", source: source, text: "# A\n\nPlayers buy coins at checkout.", kind: "doc"), .updated(1), label)
                } else {
                    try rag.remove(docId: 1)
                    XCTAssertEqual(try rag.upsert(scope: "app", source: source, text: "# B\n\nPlayers buy coins at checkout.", kind: "doc"), .added(2), label)
                }
                gate.release.signal()
                XCTAssertEqual(done.wait(timeout: .now() + 5), .success, label)
                XCTAssertEqual(try vectors(db), ["\(source) concept-1 current"], label)
                XCTAssertEqual(try rag.vectors.search(RetrievalQuery(text: "persist progress", scopes: ["app"])).map(\.source), [], label)
                XCTAssertEqual(try rag.vectors.search(RetrievalQuery(text: "purchase", scopes: ["app"])).map(\.source), [source], label)
            }
        }
    }

    // A model change during the pause: before the lookup, the resumed embedding uses the new model. Inside the embed call it
    // finishes with the old one; search under the new model never uses that vector and embedPending replaces it.
    func testAModelChangeDuringAPausedEmbeddingLeavesNoVectorThatSearchUses() throws {
        for pause in ["before the embedder is looked up", "inside the embed call"] {
            let gate = Gate(), lookup = pause.hasPrefix("before"), model = Locked("concept-1")
            let (db, rag) = open("model-\(lookup).db") {
                if lookup { gate.hold() }
                return PausingEmbedder(id: model.v, gate: lookup ? nil : gate)
            }
            gate.arm()
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = try? rag.upsert(scope: "app", source: "docs/a.md", text: "# A\n\nThe game writes a checkpoint.", kind: "doc")
                done.signal()
            }
            XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success, pause)
            model.v = "concept-2"
            XCTAssertEqual(try rag.embedPending(), 1, pause)
            gate.release.signal()
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success, pause)
            let q = RetrievalQuery(text: "persist progress", scopes: ["app"])
            if lookup {
                XCTAssertEqual(try vectors(db), ["docs/a.md concept-2 current"], pause)
                XCTAssertEqual(try rag.vectors.search(q).map(\.source), ["docs/a.md"], pause)
            } else {
                XCTAssertEqual(try vectors(db), ["docs/a.md concept-1 current"], pause)              // the old model's vector
                XCTAssertEqual(try rag.vectors.search(q).map(\.source), [], pause)                    // is not used by the new one
            }
            XCTAssertEqual(try rag.embedPending(), lookup ? 0 : 1, pause)
            XCTAssertEqual(try vectors(db), ["docs/a.md concept-2 current"], pause)
        }
    }

    // A passage the model cannot embed stays keyword-only, and embedPending counts it on every call: its count is the passages it
    // tried (at most `limit`), not the vectors it stored, so a loop until it returns 0 would not end.
    func testAPassageTheModelCannotEmbedStaysKeywordOnlyAndIsTriedOnEveryCall() throws {
        let model = Locked<String?>(nil)
        let (db, rag) = open("pending.db", chunker: MarkdownChunker(maxChars: 40)) { model.v.map { PausingEmbedder(id: $0) } }
        let text = "The game writes a checkpoint.\n\nThis paragraph is unembeddable.\n\nPlayers buy coins at checkout."
        XCTAssertEqual(try rag.upsert(scope: "app", source: "docs/a.md", text: text, kind: "doc"), .added(1))
        XCTAssertEqual(try rag.embedPending(), 0)                                                        // no model
        model.v = "concept-1"
        XCTAssertEqual(try rag.embedPending(limit: 0), 0)
        XCTAssertEqual(try rag.embedPending(), 3)                                                        // two stored, one failed
        XCTAssertEqual(try vectors(db), ["docs/a.md concept-1 current", "docs/a.md concept-1 current"])
        XCTAssertEqual(try rag.embedPending(), 1)
        XCTAssertEqual(try rag.embedPending(), 1)
        XCTAssertEqual(try rag.search(RetrievalQuery(text: "unembeddable", scopes: ["app"])).map(\.text), ["[docs/a.md]\nThis paragraph is unembeddable."])
        XCTAssertEqual(try rag.search(RetrievalQuery(text: "purchase", scopes: ["app"])).map(\.text), ["[docs/a.md]\nPlayers buy coins at checkout."])
        model.v = "concept-2"
        XCTAssertEqual(try rag.embedPending(), 3)                                                        // two old vectors and the failure
        XCTAssertEqual(try rag.embedPending(), 1)                                                        // the failure again
        XCTAssertEqual(try vectors(db), ["docs/a.md concept-2 current", "docs/a.md concept-2 current"])
    }

    // embedPending selects its pending passages with one model and embeds them with that same model: a provider that returns
    // nil on a later lookup (the model was unloaded meanwhile) cannot make it count a passage it never tried.
    func testEmbedPendingEmbedsWithTheModelItSelectedWith() throws {
        let model = CountingEmbedder(), lookups = Locked<Int?>(nil)       // nil: no model; then the model on the first lookup only
        let (db, rag) = open("once.db") {
            var first = false
            lookups.withValue { n in first = n == 0; n = n.map { $0 + 1 } }
            return first ? model : nil
        }
        XCTAssertEqual(try rag.upsert(scope: "app", source: "docs/a.md", text: "# A\n\nThe game writes a checkpoint.", kind: "doc"), .added(1))
        lookups.v = 0
        let tried = try rag.embedPending()
        XCTAssertEqual(tried, 1)
        XCTAssertEqual(model.calls.v, 1, "embedPending returned \(tried) after \(model.calls.v) model calls")
        XCTAssertEqual(try vectors(db), ["docs/a.md concept-1 current"])
        lookups.v = 0                                                      // the same model is available again
        XCTAssertEqual(try rag.embedPending(), 0)
        XCTAssertEqual(model.calls.v, 1)
    }
}
