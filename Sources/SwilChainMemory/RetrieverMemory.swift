// Long-term memory in a DocumentIndex (for example SQLiteRetriever): items are documents of one kind, and recall is the index's
// relevance search re-ranked by an injected ranking, then cut to k items and a character budget. Duplicate texts (the same item
// in two scopes) count once, and hits the index flags as injection suspects are never returned.
import Foundation
@_spi(Internal) import SwilChainCore

/// Stores memories as documents and recalls ranked passages within a character budget.
public final class RetrieverMemory: SyncMemory {
    let index: any DocumentIndex
    let kind: String
    /// The scopes searched for a recall in `scope` (for example the scope plus a shared one).
    let scopes: @Sendable (String) -> [String]
    /// Reorders the relevance-ordered candidates (keep the order to rank by relevance alone).
    let rank: @Sendable ([MemoryItem]) -> [MemoryItem]
    /// Turns a passage back into the item's text (for example by dropping a title line the chunker added).
    let clean: @Sendable (String) -> String
    /// Extra candidates fetched beyond k, so ranking and the filters still leave enough.
    let overfetch: Int
    /// Lifetime of a remembered item without its own `ttl_days` metadata; nil keeps it until forgotten.
    let ttlDays: @Sendable () -> Double?

    /// Configures storage, scope mapping, ranking, text cleanup and expiry for memory items.
    public init(index: any DocumentIndex, kind: String, scopes: @escaping @Sendable (String) -> [String] = { [$0] },
                rank: @escaping @Sendable ([MemoryItem]) -> [MemoryItem] = { $0 }, clean: @escaping @Sendable (String) -> String = { $0 },
                overfetch: Int = 3, ttlDays: @escaping @Sendable () -> Double? = { nil }) {
        self.index = index
        self.kind = kind
        self.scopes = scopes
        self.rank = rank
        self.clean = clean
        self.overfetch = overfetch
        self.ttlDays = ttlDays
    }

    /// Stores `item.text` under (scope, `item.id` as the source). Returns the document id, or "" when the index excluded it.
    /// Metadata: `title` (default: the kind) and `ttl_days`.
    @discardableResult
    public func remember(_ item: MemoryItem) async throws -> String {
        let ttl = item.metadata["ttl_days"].isNull ? ttlDays() : item.metadata["ttl_days"].dbl
        return try await index.ingest(scope: item.scope, source: item.id, text: item.text, kind: kind, title: item.metadata["title"].str ?? kind,
                                revision: "", sdk: "", ttlDays: ttl).map(String.init) ?? ""
    }

    /// Items have the document id as `id` and `source` in their metadata. Up to `k` items in `rank`'s order: injection suspects
    /// and texts already listed are skipped before counting, so the overfetched candidates take their places, and the first
    /// item that would go over `maxChars` ends the list.
    public func recall(_ query: String, scope: String, k: Int, maxChars: Int) async throws -> [MemoryItem] {
        guard k > 0, maxChars > 0 else { return [] }
        let hits = try await index.search(RetrievalQuery(text: query, scopes: scopes(scope), k: k + max(0, overfetch), kinds: [kind]))
        return try await Blocking.run { self.select(hits, k: k, maxChars: maxChars) }
    }

    private func select(_ hits: [Document], k: Int, maxChars: Int) -> [MemoryItem] {
        let items = hits.map { d in
            MemoryItem(id: String(d.id), scope: d.scope, kind: d.kind, text: clean(d.text), score: d.score,
                       metadata: ["source": J(d.source), "injection_suspect": .bool(d.injectionSuspect)])
        }
        var out: [MemoryItem] = [], used = 0, seen = Set<String>()
        for it in rank(items) where !it.metadata["injection_suspect"].truthy {     // filtered before the cut to k, so overfetch fills it
            if out.count >= k { break }
            if !seen.insert(it.text).inserted { continue }
            if used + it.text.count > maxChars { break }          // over the budget: left out, never cut
            out.append(it)
            used += it.text.count
        }
        return out
    }

    public func forget(_ id: String) async throws {
        guard let doc = Int(id) else { throw SwilError.value("no memory \(id)") }
        try await index.remove(docId: doc)
    }
}

extension RetrieverMemory {
    @discardableResult
    public func remember(_ item: MemoryItem) throws -> String { try Blocking.wait { try await self.remember(item) } }

    public func recall(_ query: String, scope: String, k: Int, maxChars: Int) throws -> [MemoryItem] {
        try Blocking.wait { try await self.recall(query, scope: scope, k: k, maxChars: maxChars) }
    }

    public func forget(_ id: String) throws { try Blocking.wait { try await self.forget(id) } }
}
