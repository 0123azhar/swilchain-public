// Blackboard: notes shown only while their file is unchanged.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainMemory
import XCTest
import os

final class BlackboardTests: Base {
    struct Hasher: FileHasher {
        var h: [String: String]
        func hashes(root: String, _ files: [String]) -> [String: String] { h.filter { files.contains($0.key) } }
    }

    func testBlackboardShowsNotesOnlyWhileTheirFileIsUnchanged() throws {
        let root = tmp
        try Files.write(Files.join(root, "A.swift"), "a")
        try Files.write(Files.join(root, "B.swift"), "b")
        var hasher = Hasher(h: ["A.swift": "h1", "B.swift": "h2"])
        let store = InMemoryNoteStore()
        func board() -> Blackboard {
            Blackboard(store: store, hasher: hasher, limits: { .init(maxNotes: 3, maxEntries: 10, keepDays: 1, k: 5, maxChars: 500) },
                       pathAllowed: { !$0.hasSuffix(".env") }, textAllowed: { !$0.contains("ignore previous") })
        }
        let notes: JSON = [["kind": "map", "file": "./A.swift", "lines": "1", "text": "alarm scheduling"],
                           ["kind": "ruled-out", "file": "B.swift", "text": "timer is fine"],
                           ["kind": "guess", "file": "A.swift", "text": "x"], ["kind": "map", "file": "../etc", "text": "x"]]
        XCTAssertEqual(board().record(run: 1, scope: "app", author: "build", backend: "sim", root: root, notes), 2)
        XCTAssertEqual(board().recall(run: 1, scope: "app", root: root, query: "alarm").map(\.line),
                       ["- [map] A.swift:1 — alarm scheduling\n", "- [ruled-out] B.swift — timer is fine\n"])      // own notes, relevance first
        XCTAssertEqual(board().recall(run: 1, scope: "app", root: root, query: "alarm", sharedOnly: true).map(\.kind), ["map"])
        XCTAssertEqual(board().recall(run: 2, scope: "app", root: root, query: "alarm").map(\.file), ["A.swift"])   // other runs: shared and relevant only
        XCTAssertEqual(board().recall(run: 2, scope: "app", root: root, query: "zebra"), [])
        hasher.h["A.swift"] = "h3"                                                                         // the file changed
        XCTAssertEqual(board().recall(run: 2, scope: "app", root: root, query: "alarm"), [])
        board().record(run: 3, scope: "app", author: "qa", backend: "sim", root: root, [["kind": "map", "file": "A.swift", "lines": "1", "text": "alarm fires"]])
        XCTAssertEqual(try Blocking.wait { try await store.notes(scope: "app", run: 0, shared: ["map"], limit: 10) }.map(\.text), ["alarm fires"])   // same place: replaced
    }

    // One note about a folder made git refuse the whole list, so no note was stored, and none was handed on.
    func testANoteAboutAFolderCostsNoOtherNote() throws {
        try Files.write(Files.join(tmp, "Sources/A.swift"), "a")
        try Files.write(Files.join(tmp, "locked.txt"), "x")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: Files.join(tmp, "locked.txt"))
        XCTAssertEqual(GitBlobHasher().hashes(root: tmp, ["Sources", "Sources/A.swift", "locked.txt", "gone.swift"]).keys.sorted(), ["Sources/A.swift"])
        let board = Blackboard(store: InMemoryNoteStore())
        let notes: JSON = [["kind": "map", "file": "Sources", "text": "all the sources"], ["kind": "map", "file": "Sources/A.swift", "text": "alarm scheduling"]]
        XCTAssertEqual(board.record(run: 1, scope: "app", author: "build", backend: "sim", root: tmp, notes), 1)
        XCTAssertEqual(board.recall(run: 2, scope: "app", root: tmp, query: "alarm").map(\.file), ["Sources/A.swift"])
    }

    // iOS has no git to ask: there the hash is computed, and it must be the one that Git gives.
    func testTheHashComputedWithoutGitIsTheOneOfGit() throws {
        XCTAssertEqual(gitBlobHash(Data()), "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
        XCTAssertEqual(gitBlobHash(Data("hello\n".utf8)), "ce013625030ba8dba906f756967f9e9ca394464a")
        let bytes = Data((0...255).map { UInt8($0) })
        try bytes.write(to: URL(fileURLWithPath: Files.join(tmp, "any.bin")))
        XCTAssertEqual(GitBlobHasher().hashes(root: tmp, ["any.bin"]), ["any.bin": gitBlobHash(bytes)])          // on a Mac the left side is git's own answer
    }

    // Retention per scope: notes older than keepDays go, the newest maxEntries stay, other scopes are untouched. Recall: k notes
    // at most, and a line that would pass maxChars ends the list (a line that exactly fills it is kept).
    func testRetentionAndRecallBoundaries() async throws {
        let store = InMemoryNoteStore(), t = now()
        func note(_ text: String, scope: String = "app", ts: Double) -> BoardNote {
            BoardNote(ts: ts, scope: scope, run: 1, author: "a", backend: "b", kind: "map", file: "A.swift", lines: text, blob: "h1", text: text)
        }
        try await store.save([note("old", ts: t - 2 * 86400), note("first", ts: t), note("day", ts: t - 86400 + 60), note("lib", scope: "lib", ts: t)],
                             shared: ["map"], keepDays: 1, maxEntries: 2)
        try await store.save([note("new", ts: t)], shared: ["map"], keepDays: 1, maxEntries: 2)
        let app = try await store.notes(scope: "app", run: 1, shared: ["map"], limit: 10).map(\.text)
        let lib = try await store.notes(scope: "lib", run: 1, shared: ["map"], limit: 10).map(\.text)
        XCTAssertEqual(app, ["new", "day"])
        XCTAssertEqual(lib, ["lib"])
        try Files.write(Files.join(tmp, "A.swift"), "a")
        let line = note("new", ts: t).line.count
        func recall(k: Int, maxChars: Int) async -> [String] {
            await Blackboard(store: store, hasher: Hasher(h: ["A.swift": "h1"]), limits: { .init(k: k, maxChars: maxChars) })
                .recall(run: 1, scope: "app", root: tmp, query: "").map(\.text)
        }
        let one = await recall(k: 1, maxChars: 500), exact = await recall(k: 5, maxChars: line), short = await recall(k: 5, maxChars: line - 1)
        XCTAssertEqual(one, ["new"])
        XCTAssertEqual(exact, ["new"])
        XCTAssertEqual(short, [])
    }
}
