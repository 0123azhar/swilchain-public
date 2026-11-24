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
}
