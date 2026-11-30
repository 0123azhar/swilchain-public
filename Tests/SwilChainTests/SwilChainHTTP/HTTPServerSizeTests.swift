import Foundation
import Network
import SwilChainHTTP
import XCTest

final class HTTPServerSizeTests: XCTestCase {
    // Control the exact wire length, including the blank line ending the headers.
    private func post(port: UInt16, headBytes: Int, body: Data) async -> String {
        let prefix = "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(body.count)\r\nX-Padding: "
        let head = prefix + String(repeating: "a", count: headBytes - prefix.utf8.count - 4) + "\r\n\r\n"
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: DispatchQueue(label: "http.size.client"))
        defer { connection.cancel() }
        connection.send(content: Data(head.utf8) + body, completion: .idempotent)
        // The server closes each connection after its short answer, or without an answer on rejection.
        return await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 4096, maximumLength: 4096) { data, _, _, _ in
                continuation.resume(returning: String(decoding: data ?? Data(), as: UTF8.self))
            }
        }
    }

    func testBodyAndHeaderByteBoundaries() async throws {
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "http.size.server")) { request in
            HTTPResponse(status: 200, headers: [:], body: Data("bytes=\(request.body.count)".utf8))
        }
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port)
        let limit = HTTPServer.maxBody
        let head = 128
        // Total request sizes below, at, and above the old combined cutoff.
        for size in [limit - head - 1, limit - head, limit - head + 1, limit - 1, limit] {
            let response = await post(port: port, headBytes: head, body: Data(repeating: 65, count: size))
            XCTAssertTrue(response.hasSuffix("bytes=\(size)"), "Expected \(size) body bytes with \(head) header bytes")
        }
        let tooLarge = await post(port: port, headBytes: head, body: Data(repeating: 65, count: limit + 1))
        XCTAssertEqual(tooLarge, "")
        // An empty request body still leaves the original 1 MiB ceiling on the request head.
        for size in [limit, limit + 1] {
            let response = await post(port: port, headBytes: size, body: Data())
            if size == limit { XCTAssertTrue(response.hasSuffix("bytes=0")) }
            else { XCTAssertEqual(response, "") }
        }
    }
}
