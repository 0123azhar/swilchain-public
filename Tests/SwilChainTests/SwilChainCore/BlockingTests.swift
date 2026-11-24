// Blocking.wait from a plain thread.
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

final class BlockingTests: Base {
    func testBlockingWaitRoundTripsFromAPlainThread() async throws {
        let v: Int = try await withCheckedThrowingContinuation { c in
            Thread.detachNewThread {
                c.resume(with: Result { try Blocking.wait { await Task.yield(); return 41 + 1 } })
            }
        }
        XCTAssertEqual(v, 42)
    }
}
