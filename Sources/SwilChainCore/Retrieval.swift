// Retrieval seams: embedders, retrievers and document indexes. StudioCore's Rag and Embed are the first implementations.
import Foundation

/// Maps passages and queries into a common vector space.
public protocol Embedder: Sendable {
    /// Model name and version. Stored with every vector; vectors from another id are ignored and re-embedded.
    var id: String { get }
    /// Unit-length vector for a passage (or a search query when `query` is true), or nil when it cannot be embedded.
    func embed(_ text: String, query: Bool) async -> [Float]?
}

extension Embedder {
    /// Compatibility for synchronous indexers doing SQLite and vector work on a plain thread.
    @available(*, noasync)
    public func embed(_ text: String, query: Bool) -> [Float]? {
        try! Blocking.wait { await self.embed(text, query: query) }
    }
}

/// A retrieved passage with source provenance, ranking and trust information.
public struct Document: Sendable {
    /// Identifier of the indexed document containing the passage.
    public var id: Int
    /// Retrieved passage text.
    public var text: String
    /// Provenance identifying the source, search namespace, category, title and versions.
    public var source: String, scope: String, kind: String, title: String, revision: String, sdk: String
    /// Retrieval and expiry timestamps in Unix seconds, when known.
    public var retrieved: Double?, expires: Double?
    /// Whether the passage has been marked stale or has expired.
    public var stale: Bool
    /// Relevance score used to order this hit.
    public var score: Double
    /// Vector similarity, when an embedding contributed to the result.
    public var similarity: Double?
    /// Whether the passage was flagged for potential prompt injection.
    public var injectionSuspect: Bool

    /// Packages passage text with its provenance and ranking information.
    public init(id: Int, text: String, source: String = "", scope: String = "", kind: String = "", title: String = "", revision: String = "",
                sdk: String = "", retrieved: Double? = nil, expires: Double? = nil, stale: Bool = false, score: Double = 0,
                similarity: Double? = nil, injectionSuspect: Bool = false) {
        self.id = id
        self.text = text
        self.source = source
        self.scope = scope
        self.kind = kind
        self.title = title
        self.revision = revision
        self.sdk = sdk
        self.retrieved = retrieved
        self.expires = expires
        self.stale = stale
        self.score = score
        self.similarity = similarity
        self.injectionSuspect = injectionSuspect
    }

    /// Serializes a hit with provenance, scores rounded to three places and a retrieval date.
    public var json: JSON {
        var hit: JSON = ["text": J(text), "doc_id": .int(id), "source": J(source), "scope": J(scope), "kind": J(kind), "title": J(title),
                         "revision": J(revision), "sdk": J(sdk), "retrieved": J(fmtTime(retrieved ?? 0, "yyyy-MM-dd")),
                         "stale": .bool(stale), "score": .double((score * 1000).rounded() / 1000), "untrusted_data": true,
                         "injection_suspect": .bool(injectionSuspect)]
        if let sim = similarity { hit["similarity"] = .double((sim * 1000).rounded() / 1000) }
        return hit
    }
}

/// Search text, scope restrictions and ranking options.
public struct RetrievalQuery: Sendable {
    /// Words or question to search for.
    public var text: String
    /// Namespaces that may contribute results.
    public var scopes: [String]
    /// Maximum number of results to return.
    public var k = 5
    /// Allowed document categories. An empty list admits all categories.
    public var kinds: [String] = []
    /// Whether expired or stale documents are eligible.
    public var includeStale = false
    /// Whether to use semantic ranking when an embedder is available.
    public var semantic = true

    /// Defines a bounded search within the supplied namespaces.
    public init(text: String, scopes: [String], k: Int = 5, kinds: [String] = [], includeStale: Bool = false, semantic: Bool = true) {
        self.text = text
        self.scopes = scopes
        self.k = k
        self.kinds = kinds
        self.includeStale = includeStale
        self.semantic = semantic
    }
}

/// Finds relevant passages in a caller-selected set of scopes.
public protocol Retriever: Sendable {
    /// Returns ranked passages matching the query and its restrictions.
    func search(_ q: RetrievalQuery) async throws -> [Document]
}

/// Searches for passages on the calling thread.
public protocol SyncRetriever: Retriever {
    /// Returns ranked passages on the calling thread.
    func search(_ q: RetrievalQuery) throws -> [Document]
}

/// A searchable collection supporting document ingestion and removal.
public protocol DocumentIndex: Retriever {
    /// The new document's id; nil when it was excluded (blocked or secret).
    @discardableResult
    func ingest(scope: String, source: String, text: String, kind: String, title: String, revision: String, sdk: String,
                ttlDays: Double?) async throws -> Int?
    /// Removes a document and its indexed passages.
    func remove(docId: Int) async throws
}

/// Synchronous tier of `DocumentIndex`.
public protocol SyncDocumentIndex: DocumentIndex, SyncRetriever {
    /// The new document's id; nil when it was excluded (blocked or secret).
    @discardableResult
    func ingest(scope: String, source: String, text: String, kind: String, title: String, revision: String, sdk: String,
                ttlDays: Double?) throws -> Int?
    /// Removes the document on the calling thread.
    func remove(docId: Int) throws
}
