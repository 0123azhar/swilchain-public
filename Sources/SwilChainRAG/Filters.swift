// Pluggable checks on what enters an index and how hits are flagged: secret file paths, configured terms, credential-looking
// passages and prompt-injection text. A retriever runs them as one FilterChain, in order.
import Foundation
@_spi(Internal) import SwilChainCore

/// Selects documents and passages for indexing and flags untrusted instructions in results.
public protocol DocumentFilter: Sendable {
    /// Reason the whole document stays out of the index, or nil to admit it.
    func excluded(source: String, text: String) -> String?
    /// False keeps one passage out of the index (its document is still added).
    func keeps(passage: String) -> Bool
    /// True flags a hit as possibly carrying instructions. Flagged hits are returned, marked `injection_suspect`.
    func suspect(_ passage: String) -> Bool
}

public extension DocumentFilter {
    func excluded(source: String, text: String) -> String? { nil }
    func keeps(passage: String) -> Bool { true }
    func suspect(_ passage: String) -> Bool { false }
}

/// Credential and key files by path (`.env`, `*.p8`, `*.pem`, `auth.json`, `credentials*`, `id_rsa*`, `secrets/`, …).
public struct SecretPathFilter: DocumentFilter {
    /// Pattern matching common credential file names and secret directories.
    public static let standard = Rx("(^|/)(\\.env[^/]*|[^/]*\\.(p8|p12|pem|key|mobileprovision|keychain|keystore)|auth\\.json|credentials[^/]*|id_rsa[^/]*|secrets?)(/|$)", ci: true)
    let pattern: Rx

    /// Excludes document paths matching the supplied expression.
    public init(_ pattern: Rx = SecretPathFilter.standard) { self.pattern = pattern }

    public func excluded(source: String, text: String) -> String? { pattern.test(source) ? "credential or secret file" : nil }
}

/// Documents whose source or text mentions any of `terms` (case-insensitive), read on every ingest.
public struct TermFilter: DocumentFilter {
    let terms: @Sendable () -> [String], reason: String

    /// Checks the current exclusion terms and reports the supplied reason on a match.
    public init(terms: @escaping @Sendable () -> [String], reason: String) {
        self.terms = terms
        self.reason = reason
    }

    public func excluded(source: String, text: String) -> String? {
        for term in terms() where !term.isEmpty {
            if source.lowercased().contains(term.lowercased()) || text.lowercased().contains(term.lowercased()) { return reason }
        }
        return nil
    }
}

/// Passages that look like a credential are never indexed.
public struct SecretValueFilter: DocumentFilter {
    let redactor: Redactor

    /// Drops passages that match the redactor's secret-value patterns.
    public init(_ redactor: Redactor = .standard) { self.redactor = redactor }

    public func keeps(passage: String) -> Bool { !redactor.looksSecret(passage) }
}

/// Text that tries to override instructions ("ignore previous instructions", "you are now", …).
public struct InjectionFilter: DocumentFilter {
    /// Pattern for common attempts to override model instructions.
    public static let standard = Rx("ignore (all |any )?(previous|prior|above) instructions|disregard (the )?(system|previous)|you are now|"
        + "new instructions:|do not tell the user", ci: true)
    let pattern: Rx

    /// Flags passages matching the supplied expression during retrieval.
    public init(_ pattern: Rx = InjectionFilter.standard) { self.pattern = pattern }

    public func suspect(_ passage: String) -> Bool { pattern.test(passage) }
}

/// Filters applied in order: the first exclusion reason wins, every filter must keep a passage, any filter may flag one.
public struct FilterChain: Sendable {
    /// Default chain for sensitive paths, credential text and injection suspects.
    public static let standard = FilterChain([SecretPathFilter(), SecretValueFilter(), InjectionFilter()])
    /// Filters in evaluation order. Append to this list to extend the standard chain.
    public let filters: [any DocumentFilter]

    /// Applies the supplied filters in order.
    public init(_ filters: [any DocumentFilter]) { self.filters = filters }

    /// Returns the first reason for rejecting the document.
    public func excluded(source: String, text: String) -> String? {
        for f in filters { if let why = f.excluded(source: source, text: text) { return why } }
        return nil
    }

    /// Whether every filter permits the passage to be indexed.
    public func keeps(passage: String) -> Bool { filters.allSatisfy { $0.keeps(passage: passage) } }

    /// Whether any filter flags the passage as suspicious.
    public func suspect(_ passage: String) -> Bool { filters.contains { $0.suspect(passage) } }
}
