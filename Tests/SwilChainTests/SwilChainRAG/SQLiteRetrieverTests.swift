// SQLiteRetriever: filters, scopes, embedding retrieval and fusion.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainEmbed
@_spi(Internal) import SwilChainRAG
import XCTest
import os

final class SQLiteRetrieverTests: Base {
    final class Log: SyncAuditor, @unchecked Sendable {
        var events: [String] = []
        func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) throws {
            events.append("\(event) \(actor) \(ref ?? "") \(data["reason"].s)")
        }
    }

    struct NoDrafts: DocumentFilter {
        func excluded(source: String, text: String) -> String? { source.hasPrefix("draft/") ? "draft" : nil }
        func suspect(_ passage: String) -> Bool { passage.contains("sudo") }
    }

    actor Fixed: Retriever {
        init(sources: [String]) { self.sources = sources }
        let sources: [String]
        func search(_ q: RetrievalQuery) throws -> [Document] { sources.prefix(q.k).map { Document(id: 0, text: $0, source: $0, scope: "s") } }
    }

    func index(_ auditor: (any SyncAuditor)? = nil, embedder: (any Embedder)? = nil, filters: FilterChain = .standard) throws -> SQLiteRetriever {
        let db = SQLiteDatabase(path: { [tmp] in Files.join(tmp, "rag.db") }) { c in
            guard c.exec(SQLiteRetriever.ddl) else { throw SwilError.runtime(c.errorMessage) }
        }
        return SQLiteRetriever(db: db, embedder: { embedder }, minSimilarity: { 0.5 }, filters: filters, auditor: auditor)
    }

    func testStandaloneIndexFiltersAndScopes() throws {
        let log = Log()
        let rag = try index(log, filters: FilterChain(FilterChain.standard.filters + [NoDrafts()]))
        let a = try rag.upsert(scope: "app", source: "docs/a.md", text: "# Save\n\nquokka saves", kind: "doc", ttlDays: 1)
        guard case .added(let id) = a else { return XCTFail("\(a)") }
        XCTAssertEqual(try rag.upsert(scope: "app", source: "docs/a.md", text: "# Save\n\nquokka saves", kind: "doc", ttlDays: 1), .unchanged(id))
        XCTAssertEqual(try rag.ingest(scope: "app", source: "draft/x.md", text: "quokka", kind: "doc", title: "", revision: "", sdk: "", ttlDays: nil), nil)
        XCTAssertEqual(try rag.upsert(scope: "app", source: ".env", text: "x", kind: "doc").description, "excluded: credential or secret file")
        XCTAssertEqual(log.events, ["rag.excluded rag draft/x.md draft", "rag.excluded rag .env credential or secret file"])
        _ = try rag.upsert(scope: "app", source: "docs/b.md", text: "quokka with sudo rm", kind: "doc")
        _ = try rag.upsert(scope: "other", source: "docs/c.md", text: "quokka elsewhere", kind: "doc")
        _ = try rag.upsert(scope: "app", source: "docs/k.md", text: "quokka sk-abcdefghijklmnopqrstuvwx", kind: "doc")      // passage never indexed
        let hits = try rag.search(RetrievalQuery(text: "quokka", scopes: ["app"], k: 10))
        XCTAssertEqual(hits.map(\.source).sorted(), ["docs/a.md", "docs/b.md"])
        XCTAssertEqual(hits.first { $0.source == "docs/b.md" }?.injectionSuspect, true)
        XCTAssertNotNil(hits.first { $0.source == "docs/a.md" }?.expires)
        XCTAssertEqual(try rag.keyword.search(RetrievalQuery(text: "quokka", scopes: ["other"])).map(\.source), ["docs/c.md"])
        try rag.remove(docId: id)
        XCTAssertEqual(try rag.search(RetrievalQuery(text: "quokka", scopes: ["app"])).map(\.source), ["docs/b.md"])
    }

    // A page that a filter turned away on its next ingest stayed in the index with its earlier text, and searches went on finding it.
    func testADocumentThatIsExcludedLaterLeavesTheIndex() throws {
        struct NoSecrets: DocumentFilter {
            func excluded(source: String, text: String) -> String? { text.contains("internal") ? "internal" : nil }
        }
        let rag = try index(embedder: ConceptEmbedder(), filters: FilterChain([NoSecrets()]))
        for scope in ["app", "other"] { _ = try rag.upsert(scope: scope, source: "docs/a.md", text: "save the quokka", kind: "doc") }
        XCTAssertEqual(try rag.upsert(scope: "app", source: "docs/a.md", text: "internal: save the quokka", kind: "doc"), .excluded("internal"))
        XCTAssertEqual(try rag.search(RetrievalQuery(text: "quokka", scopes: ["app", "other"])).map(\.scope), ["other"])
        guard case .added = try rag.upsert(scope: "app", source: "docs/a.md", text: "save the quokka", kind: "doc") else { return XCTFail("still there") }
    }

    func testEmbeddingRetrieverAndFusion() throws {
        let rag = try index(embedder: ConceptEmbedder())
        _ = try rag.upsert(scope: "app", source: "docs/save.md", text: "# Storage\n\nThe game writes a checkpoint.", kind: "doc")
        _ = try rag.upsert(scope: "app", source: "docs/shop.md", text: "# Shop\n\nCoins at checkout.", kind: "doc")
        let q = RetrievalQuery(text: "persist progress", scopes: ["app"])
        XCTAssertTrue(try rag.keyword.search(q).isEmpty)                                      // no shared word
        let meaning = try rag.vectors.search(q)
        XCTAssertEqual(meaning.map(\.source), ["docs/save.md"])
        XCTAssertEqual(meaning.first?.similarity, 1)
        XCTAssertEqual(try rag.search(q).map(\.source), ["docs/save.md"])
        XCTAssertTrue(try rag.search(RetrievalQuery(text: "persist progress", scopes: ["app"], semantic: false)).isEmpty)
        let fusion = RankFusionRetriever([Fixed(sources: ["x", "y", "z"]), Fixed(sources: ["y", "x"])])
        XCTAssertEqual(try fusion.search(RetrievalQuery(text: "", scopes: [], k: 2)).map(\.source), ["x", "y"])   // x and y tie; x was seen first
        XCTAssertEqual(try fusion.search(RetrievalQuery(text: "", scopes: [], k: 9)).last?.source, "z")
        XCTAssertEqual(RankFusion.fuse([[3, 1], [1, 2]], before: <).map(\.key), [1, 3, 2])
    }
}
