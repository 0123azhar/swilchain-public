// RAG loaders.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainEmbed
@_spi(Internal) import SwilChainRAG
import XCTest
import os

final class LoadersTests: Base {
    func testLoaders() throws {
        let off = EmbedderLoader(dirs: { [tmp] in [tmp] }, enabled: { false })
        XCTAssertNil(try Blocking.wait { await off.current })
        XCTAssertNil(EmbedderLoader(dirs: { [tmp] in [tmp] }).installedDir)
        XCTAssertEqual(MarkdownChunker(maxChars: 6).chunks("one\n\ntwo\n\nthree", title: "t"), ["[t]\none\n\ntwo", "[t]\nthree"])
        let fetched = OSAllocatedUnfairLock(initialState: [String]())
        let page = "<html><title>Guide</title><nav>menu</nav><h1>Saving</h1><p>" + String(repeating: "Write a checkpoint often. ", count: 10) + "</p></html>"
        let web = WebDocumentLoader(approvedDomains: { ["example.com"] }) { url in fetched.withLock { $0.append(url) }; return Data(page.utf8) }
        XCTAssertEqual(try web.load("https://evil.test/x"), .excluded("evil.test is not an approved domain"))
        guard case .document(let title, let text) = try web.load("https://docs.example.com/save") else { return XCTFail() }
        XCTAssertEqual(title, "Guide")
        XCTAssertTrue(text.hasPrefix("# Saving\n\nWrite a checkpoint"))
        XCTAssertFalse(text.contains("menu"))
        XCTAssertEqual(try WebDocumentLoader(approvedDomains: { ["apple.com"] }) { url in fetched.withLock { $0.append(url) }; return Data("{}".utf8) }
            .load("https://developer.apple.com/documentation/storekit/"), .excluded("page has no readable text"))
        XCTAssertEqual(fetched.withLock { $0 }, ["https://docs.example.com/save", "https://developer.apple.com/tutorials/data/documentation/storekit.json"])
    }

    // A heading starts a new passage once the current one passes 200 characters and labels the passages after it; a short
    // passage keeps going under the new heading. A block longer than maxChars stays whole, and blank blocks are dropped.
    func testChunkerHeadingsAndSizes() {
        let long = String(repeating: "a", count: 210), chunker = MarkdownChunker(maxChars: 300)
        XCTAssertEqual(chunker.chunks("# One\n\n\(long)\n\n# Two\n\nshort", title: "t"), ["[t › One]\n# One\n\n\(long)", "[t › Two]\n# Two\n\nshort"])
        XCTAssertEqual(chunker.chunks("# One\n\nshort\n\n# Two\n\nmore", title: "t"), ["[t › Two]\n# One\n\nshort\n\n# Two\n\nmore"])
        let huge = String(repeating: "b", count: 400)
        XCTAssertEqual(chunker.chunks("x\n\n  \n\n\(huge)", title: "t"), ["[t]\nx", "[t]\n\(huge)"])
        XCTAssertEqual(chunker.chunks("", title: "t"), [])
        XCTAssertEqual(chunker.chunks("# \(String(repeating: "h", count: 90))", title: "t").first?.hasPrefix("[t › \(String(repeating: "h", count: 80))]\n"), true)
    }
}
