// RAG loaders.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainEmbed
@_spi(Internal) import SwilChainHTTP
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

    // The part after "#" or "?" went into the address of the page's JSON, which then named no page.
    func testAnApplePageIsFoundWithAnAnchorOrAQuery() throws {
        let asked = Locked<[String]>([])
        let loader = WebDocumentLoader(approvedDomains: { ["apple.com"] }) { url in asked.withValue { $0.append(url) }; return Data("{}".utf8) }
        for tail in ["#Overview", "?language=objc", "/?language=objc#Overview", "/#Overview", ""] {
            _ = try loader.load("https://developer.apple.com/documentation/swiftui/view" + tail)
        }
        XCTAssertEqual(Set(asked.v), ["https://developer.apple.com/tutorials/data/documentation/swiftui/view.json"])
    }

    // Only the address passed in was checked against the approved domains. A redirect brought in a page from anywhere under the approved
    // address, `file://approved.domain/…` read a file on this Mac, and an error page was indexed as the document.
    func testOnlyAPageFromAnApprovedDomainIsLoaded() throws {
        let asked = Locked<[String]>([]), long = String(repeating: "Write a checkpoint often. ", count: 10)
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "loader.domains")) { r in
            asked.withValue { $0.append((r.headers["host"] ?? "").split(separator: ":")[0] + r.path) }
            let port = (r.headers["host"] ?? "").split(separator: ":").last ?? ""
            switch r.path {
            case "/moved": return .redirect("/page")
            case "/away": return .redirect("http://localhost:\(port)/page")
            case "/gone": return HTTPResponse(status: 404, headers: ["Content-Type": "text/html"], body: Data("<p>\(long)</p>".utf8))
            default: return .html("<title>Guide</title><p>\(long)</p>")
            }
        }
        defer { listener.cancel() }
        let site = "http://127.0.0.1:\(try XCTUnwrap(listener.port))", loader = WebDocumentLoader(approvedDomains: { ["127.0.0.1", "example.com"] })
        XCTAssertEqual(try loader.load(site + "/moved"), .document(title: "Guide", text: long.trimmed))
        XCTAssertEqual(try loader.load(site + "/away"), .excluded("localhost is not an approved domain"))
        XCTAssertThrowsError(try loader.load(site + "/gone")) { XCTAssertEqual("\($0)", "HTTP 404 from 127.0.0.1") }
        XCTAssertEqual(asked.v, ["127.0.0.1/moved", "127.0.0.1/page", "127.0.0.1/away", "127.0.0.1/gone"])
        let file = Files.join(tmp, "private.html")
        try Files.write(file, "<p>\(long)</p>")
        XCTAssertEqual(try loader.load("file://example.com" + file), .excluded("only http(s) URLs can be fetched"))
    }

    func testABrokenPageTakesNoLongerThanAnyOther() throws {
        for broken in ["<", "<!--", "<script>", "<script>a<b</script"] {
            let page = Data(("<p>" + String(repeating: "Hello ", count: 50) + "</p>" + String(repeating: broken, count: 60_000)).utf8), t0 = now()
            guard case .document(_, let text) = try WebDocumentLoader(approvedDomains: { ["example.com"] }, fetch: { _ in page }).load("https://example.com/") else {
                return XCTFail("not loaded")
            }
            XCTAssertLessThan(now() - t0, 3, broken)
            XCTAssertTrue(text.hasPrefix("Hello Hello"), broken)
        }
    }

    // "<" in a script opened a tag that ended after the script's own end, so everything that followed counted as script.
    func testWhatFollowsAScriptIsRead() {
        for script in ["<script>for (i = 0; i < n; i++) { s = \"</p>\" }</script>", "<script>if (a < b) { x() }</script>", "<SCRIPT>s = '<script>'; a<b</Script >", "<style>a::before { content: '<' }</style>",
                       "<!-- <p>old</p> -->", "<!-- a > b <script> -->", "<!--><!-- > - -->", "<nav><script>a < b</script>menu</nav>"] {
            XCTAssertEqual(TextExtract.html("<title>Guide</title><p>One</p>\(script)<p>Two</p>").text.trimmed, "One\n\nTwo", script)
        }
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
