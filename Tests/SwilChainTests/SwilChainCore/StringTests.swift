// String helpers in SwilChainCore.
@_spi(Internal) import SwilChainCore
import XCTest

final class StringTests: XCTestCase {
    func testLinesSplitsCRLF() {
        XCTAssertEqual("a\r\nb\nc".lines, ["a", "b", "c"])
    }
}
