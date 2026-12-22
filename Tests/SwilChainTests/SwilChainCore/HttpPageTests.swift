// Http.page, the downloader for pages that nobody vouches for: bounded in size and in time, and asked about every hop.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
import Network
import XCTest

final class HttpPageTests: Base {
    struct Refused: Error {}

    func testReadsNoMoreThanItsLimit() throws {
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "page.limit")) { _ in .html(String(repeating: "x", count: 500_000)) }
        defer { listener.cancel() }
        let url = "http://127.0.0.1:\(try XCTUnwrap(listener.port))/"
        XCTAssertEqual(try Http.page(url, headers: [:], timeout: 10, limit: 1000) { _ in }.data.count, 1000)
        XCTAssertEqual(try Http.page(url, headers: [:], timeout: 10, limit: 1_000_000) { _ in }.data.count, 500_000)
    }

    // A request's timeout starts again with every byte, so a page that never ends held its reader for as long as it liked.
    func testAPageThatNeverEndsTimesOut() throws {
        let queue = DispatchQueue(label: "page.drip"), listener = try NWListener(using: .tcp, on: .any), ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { c in
            c.start(queue: queue)
            @Sendable func drip(_ text: String) {
                c.send(content: Data(text.utf8), completion: .contentProcessed { error in
                    if error == nil { queue.asyncAfter(deadline: .now() + 0.05) { drip("x") } } else { c.cancel() }
                })
            }
            drip("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n")
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        wait(for: [ready], timeout: 5)
        let t0 = now()
        XCTAssertThrowsError(try Http.page("http://127.0.0.1:\(try XCTUnwrap(listener.port))/", headers: [:], timeout: 1, limit: 1_000_000) { _ in })
        XCTAssertLessThan(now() - t0, 5)
    }

    // `allow` looks names up. A name server that never answers holds a lookup for 30 seconds, and nothing can cancel it.
    func testTheTimeLimitCoversWhatAllowTakes() throws {
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "page.lookup")) { $0.path == "/a" ? .redirect("/slow") : .html("end") }
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port)
        for path in ["/slow", "/a"] {                                   // the first address, and one that a redirect leads to
            let t0 = now()
            XCTAssertThrowsError(try Http.page("http://127.0.0.1:\(port)\(path)", headers: [:], timeout: 1, limit: 100) { if $0.path == "/slow" { sleep(4) } }, path)
            XCTAssertLessThan(now() - t0, 3, path)
        }
    }

    func testEveryHopIsAskedAboutAndARefusalEndsTheDownload() throws {
        let asked = Locked<[String]>([]), served = Locked<[String]>([])
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "page.hops")) { r in
            served.withValue { $0.append(r.path) }
            return ["/a": .redirect("/b"), "/b": .redirect("/c")][r.path] ?? .html("end")
        }
        defer { listener.cancel() }
        let url = "http://127.0.0.1:\(try XCTUnwrap(listener.port))/a"
        let page = try Http.page(url, headers: [:], timeout: 10, limit: 100) { hop in asked.withValue { $0.append(hop.path) } }
        XCTAssertEqual(String(decoding: page.data, as: UTF8.self), "end")
        XCTAssertEqual(asked.v, ["/a", "/b", "/c"])
        served.v = []
        XCTAssertThrowsError(try Http.page(url, headers: [:], timeout: 10, limit: 100) { if $0.path == "/c" { throw Refused() } }) { XCTAssertTrue($0 is Refused, "\($0)") }
        XCTAssertEqual(served.v, ["/a", "/b"])
        XCTAssertThrowsError(try Http.page(url, headers: [:], timeout: 10, limit: 100) { _ in throw Refused() }) { XCTAssertTrue($0 is Refused, "\($0)") }
        XCTAssertEqual(served.v, ["/a", "/b"])                                // refused before anything was requested
    }
}
