// MCPClient: concurrent calls matched by id; a late reply never answers the next request.
@_spi(Internal) import SwilChainStore
@_spi(Internal) import SwilChainBackends
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainHTTP
@_spi(Internal) import SwilChainMCP
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainMemory
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainA2A
import XCTest

final class MCPClientTests: Base {
    func testMCPMatchesConcurrentCallsAndIgnoresLateReplies() async throws {
        // A local stdio peer replies late once. Its response must never satisfy the following request.
        let peer = """
        import json, sys
        late = None
        for line in sys.stdin:
            m = json.loads(line)
            if 'id' not in m: continue
            if m['method'] == 'slow':
                late = m
                continue
            if late:
                print(json.dumps({'id': late['id'], 'result': late['method']}), flush=True)
                late = None
            print(json.dumps({'id': m['id'], 'result': m['method']}), flush=True)
        """
        let client = MCPClient("local", client: "test") { ("/usr/bin/python3", ["-u", "-c", peer], nil) }
        do {
            _ = try await client.request("slow", timeout: 0.03)
            XCTFail("expected timeout")
        } catch { XCTAssertTrue(String(describing: error).contains("did not answer slow")) }
        async let one = client.request("one"), two = client.request("two")
        let replies = try await (one, two)
        XCTAssertEqual(replies.0.s, "one")
        XCTAssertEqual(replies.1.s, "two")
    }
}
