// A shared blackboard: notes agents leave about files in a working tree, each bound to the file's content hash when it was
// written, so a note is handed on only while its file is byte-for-byte unchanged and never goes stale. Shared kinds (by default
// `map`) reach every later run in the same scope when they share words with its task; other kinds stay within their own run.
import Foundation
@_spi(Internal) import SwilChainCore

/// A scoped observation tied to a file revision and an agent run.
public struct BoardNote: Sendable, Equatable {
    /// Storage identifier assigned to this note.
    public var id: Int
    /// Creation time in Unix seconds.
    public var ts: Double
    /// Namespace that owns the note.
    public var scope: String
    /// Run that recorded the observation.
    public var run: Int
    /// Name of the contributing agent or workflow step.
    public var author: String
    /// Backend that produced the note.
    public var backend: String
    /// Application-defined note category.
    public var kind: String
    /// Path relative to the working directory.
    public var file: String
    /// Optional source line reference.
    public var lines: String
    /// File content hash at the time of observation.
    public var blob: String
    /// Observation recorded for later recall.
    public var text: String

    /// Captures an observation together with its file and run provenance.
    public init(id: Int = 0, ts: Double, scope: String, run: Int, author: String, backend: String, kind: String, file: String,
                lines: String, blob: String, text: String) {
        self.id = id
        self.ts = ts
        self.scope = scope
        self.run = run
        self.author = author
        self.backend = backend
        self.kind = kind
        self.file = file
        self.lines = lines
        self.blob = blob
        self.text = text
    }

    /// `file` or `file:lines`.
    public var location: String { file + (lines.isEmpty ? "" : ":" + lines) }
    /// The note as one prompt line.
    public var line: String { "- [\(kind)] \(location) — \(text)\n" }
}

/// Persists and queries a bounded collection of file observations.
public protocol NoteStore: Sendable {
    /// Saves the notes in one transaction. A note of a shared kind replaces the scope's note of the same kind, file and lines; any
    /// other replaces its run's note with the same kind, file and text. Then drops the scope's notes beyond the newest `maxEntries`
    /// and every note older than `keepDays`.
    func save(_ notes: [BoardNote], shared: Set<String>, keepDays: Int, maxEntries: Int) async throws
    /// The scope's notes of shared kinds and the run's own notes, newest first.
    func notes(scope: String, run: Int, shared: Set<String>, limit: Int) async throws -> [BoardNote]
}

/// Synchronous tier: thread-bound stores (a per-thread SQLite connection) and in-memory fakes.
public protocol SyncNoteStore: NoteStore {
    /// Stores notes and applies the age and entry limits on the calling thread.
    func save(_ notes: [BoardNote], shared: Set<String>, keepDays: Int, maxEntries: Int) throws
    /// Returns eligible notes up to the limit on the calling thread.
    func notes(scope: String, run: Int, shared: Set<String>, limit: Int) throws -> [BoardNote]
}

/// Content hashes of files in a working tree.
public protocol FileHasher: Sendable {
    /// Relative path → hash, for the files that exist; missing files are left out.
    func hashes(root: String, _ files: [String]) -> [String: String]
}

/// Git blob hashes of the working-tree files, in one `git hash-object` call.
public struct GitBlobHasher: FileHasher, Sendable {
    /// Uses Git to compute content hashes in the supplied repository.
    public init() {}

    public func hashes(root: String, _ files: [String]) -> [String: String] {
        // git answers nothing at all when one of them is a folder or cannot be read
        let uniq = Set(files).filter { let f = Files.join(root, $0); return !Files.isDir(f) && FileManager.default.isReadableFile(atPath: f) }.sorted()
        guard !uniq.isEmpty else { return [:] }
        #if os(macOS)
        let r = Sh.run(["git", "-C", root, "hash-object", "--"] + uniq)
        let out = r.out.lines.map(\.trimmed).filter { !$0.isEmpty }
        guard r.ok, out.count == uniq.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(uniq, out))
        #else  // iOS has no git to ask. The hash is the same, unless a repository's settings change files on their way into Git.
        return Dictionary(uniqueKeysWithValues: uniq.compactMap { f in FileManager.default.contents(atPath: Files.join(root, f)).map { (f, gitBlobHash($0)) } })
        #endif
    }
}

/// Notes in memory, for tests and short-lived boards.
public actor InMemoryNoteStore: NoteStore {
    private var rows: [BoardNote] = []
    private var nextId = 1

    /// Creates an empty process-local note store.
    public init() {}

    public func save(_ notes: [BoardNote], shared: Set<String>, keepDays: Int, maxEntries: Int) throws {
        for var n in notes {
            rows.removeAll { shared.contains(n.kind) ? $0.scope == n.scope && $0.kind == n.kind && $0.file == n.file && $0.lines == n.lines
                                                     : $0.run == n.run && $0.kind == n.kind && $0.file == n.file && $0.text == n.text }
            n.id = nextId
            nextId += 1
            rows.append(n)
        }
        let cutoff = now() - Double(keepDays) * 86400
        rows.removeAll { $0.ts < cutoff }
        for scope in Set(notes.map(\.scope)) {
            let keep = Set(rows.filter { $0.scope == scope }.map(\.id).sorted(by: >).prefix(maxEntries))
            rows.removeAll { $0.scope == scope && !keep.contains($0.id) }
        }
    }

    public func notes(scope: String, run: Int, shared: Set<String>, limit: Int) throws -> [BoardNote] {
        return Array(rows.filter { $0.scope == scope && (shared.contains($0.kind) || $0.run == run) }.sorted { $0.id > $1.id }.prefix(limit))
    }
}

/// Shares scoped, file-linked observations between agent runs.
public final class Blackboard: Sendable {
    /// Bounds on note ingestion, retention and recall.
    public struct Limits: Sendable {
        /// Notes kept from one agent result.
        public var maxNotes = 8
        /// Notes kept per scope.
        public var maxEntries = 300
        /// Days a note is kept.
        public var keepDays = 60
        /// Notes handed to one agent, within `maxChars` of prompt lines.
        public var k = 8
        /// Character budget for recalled notes.
        public var maxChars = 1500

        /// Configures per-run input, store retention and recall budgets.
        public init(maxNotes: Int = 8, maxEntries: Int = 300, keepDays: Int = 60, k: Int = 8, maxChars: Int = 1500) {
            self.maxNotes = maxNotes
            self.maxEntries = maxEntries
            self.keepDays = keepDays
            self.k = k
            self.maxChars = maxChars
        }
    }

    let store: any NoteStore
    @_spi(Internal) public let hasher: any FileHasher
    /// Read on every call.
    let limits: @Sendable () -> Limits
    let kinds: Set<String>, shared: Set<String>
    /// Whether a note may be kept about this path / with this text (for example no secret files, no injection text).
    let pathAllowed: @Sendable (String) -> Bool, textAllowed: @Sendable (String) -> Bool
    let redact: @Sendable (String) -> String
    /// Words that never make a note relevant.
    let stopWords: Set<String>
    /// Candidates read per recall.
    @_spi(Internal) public let window = 300

    /// Combines a note store with file hashing, filtering, ranking and retention policies.
    public init(store: any NoteStore, hasher: any FileHasher = GitBlobHasher(), limits: @escaping @Sendable () -> Limits = { Limits() },
                kinds: Set<String> = ["map", "ruled-out"], shared: Set<String> = ["map"], pathAllowed: @escaping @Sendable (String) -> Bool = { _ in true },
                textAllowed: @escaping @Sendable (String) -> Bool = { _ in true }, redact: @escaping @Sendable (String) -> String = { Redactor.standard.redact($0) },
                stopWords: Set<String> = []) {
        self.store = store
        self.hasher = hasher
        self.limits = limits
        self.kinds = kinds
        self.shared = shared
        self.pathAllowed = pathAllowed
        self.textAllowed = textAllowed
        self.redact = redact
        self.stopWords = stopWords
    }

    /// Keep up to `maxNotes` of `notes` ([{kind, file, lines, text}]) about files under `root`, each with the file's current hash.
    /// Notes with an unknown kind, a path outside `root`, a missing file or disallowed text are dropped. Returns how many were stored.
    @discardableResult
    public func record(run: Int, scope: String, author: String, backend: String, root: String, _ notes: JSON) -> Int {
        try! Blocking.wait { await self.record(run: run, scope: scope, author: author, backend: backend, root: root, notes) }
    }

    private func prepare(run: Int, scope: String, author: String, backend: String, root: String, notes: JSON, limits l: Limits) -> [BoardNote] {
        guard l.maxNotes > 0, !notes.arr.isEmpty, !root.isEmpty else { return [] }
        var keep: [(kind: String, file: String, lines: String, text: String)] = []
        for n in notes.arr.prefix(l.maxNotes) {
            var file = n["file"].s.trimmed
            while file.hasPrefix("./") { file.removeFirst(2) }
            let text = redact(n["text"].s.trimmed.replacingOccurrences(of: "\n", with: " ")).cut(300)
            guard kinds.contains(n["kind"].s), !file.isEmpty, !file.hasPrefix("/"), !file.hasPrefix("~"),
                  !file.components(separatedBy: "/").contains(".."), pathAllowed(file),
                  !text.isEmpty, textAllowed(text), Files.exists(Files.join(root, file)) else { continue }
            keep.append((n["kind"].s, file, n["lines"].s.trimmed.cut(20), text))
        }
        let blobs = hasher.hashes(root: root, keep.map(\.file)), ts = now()
        return keep.compactMap { n in
            blobs[n.file].map { BoardNote(ts: ts, scope: scope, run: run, author: author, backend: backend, kind: n.kind, file: n.file,
                                          lines: n.lines, blob: $0, text: n.text) }
        }

    }

    /// The notes to hand to a run: its own first, then shared notes that share words with `query`, only those whose file is unchanged,
    /// at most `k` and `maxChars` of prompt lines (a line over the budget ends the list). `sharedOnly` leaves out the run's other
    /// kinds, for agents that must stay independent of earlier conclusions.
    public func recall(run: Int, scope: String, root: String, query: String, sharedOnly: Bool = false) -> [BoardNote] {
        try! Blocking.wait { await self.recall(run: run, scope: scope, root: root, query: query, sharedOnly: sharedOnly) }
    }

    private func select(_ rows: [BoardNote], run: Int, root: String, query: String, sharedOnly: Bool, limits l: Limits) -> [BoardNote] {
        let current = hasher.hashes(root: root, rows.map(\.file)), q = words(query)
        var scored: [(own: Bool, score: Int, note: BoardNote)] = []
        for r in rows where current[r.file] == r.blob {
            if sharedOnly && !shared.contains(r.kind) { continue }
            let own = r.run == run, score = q.intersection(words(r.file + " " + r.text)).count
            if own || score > 0 { scored.append((own, score, r)) }
        }
        scored.sort { ($0.own ? 1 : 0, $0.score, $0.note.id) > ($1.own ? 1 : 0, $1.score, $1.note.id) }
        var out: [BoardNote] = [], used = 0, seen = Set<String>()
        for e in scored {
            guard out.count < l.k, seen.insert(e.note.location + e.note.text).inserted else { continue }
            let line = e.note.line
            if used + line.count > l.maxChars { break }
            out.append(e.note)
            used += line.count
        }
        return out
    }

    /// Lowercased words of four or more letters, without stop words.
    @_spi(Internal) public func words(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 && !stopWords.contains($0) })
    }
}

// async main API
extension Blackboard {
    /// `record` off the cooperative pool (the hasher runs git and the store may block).
    @discardableResult
    public func record(run: Int, scope: String, author: String, backend: String, root: String, _ notes: JSON) async -> Int {
        let l = limits()
        let rows = try! await Blocking.run { self.prepare(run: run, scope: scope, author: author, backend: backend, root: root, notes: notes, limits: l) }
        guard !rows.isEmpty, (try? await store.save(rows, shared: shared, keepDays: max(1, l.keepDays), maxEntries: max(1, l.maxEntries))) != nil else { return 0 }
        return rows.count
    }

    /// `recall` off the cooperative pool.
    public func recall(run: Int, scope: String, root: String, query: String, sharedOnly: Bool = false) async -> [BoardNote] {
        let l = limits()
        guard l.k > 0, l.maxChars > 0, !root.isEmpty,
              let rows = try? await store.notes(scope: scope, run: run, shared: shared, limit: window), !rows.isEmpty else { return [] }
        return try! await Blocking.run { self.select(rows, run: run, root: root, query: query, sharedOnly: sharedOnly, limits: l) }
    }
}
