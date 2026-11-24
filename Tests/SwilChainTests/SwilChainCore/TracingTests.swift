// NoopTracer passes results and errors through.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
import XCTest
import os

final class TracingTests: Base {
    func testNoopTracerRecordsNothingAndPassesResultsAndErrorsThrough() {
        let t: SyncTracer = NoopTracer()
        XCTAssertEqual(t.open("step", "x", SpanAttributes(run: 1), parent: nil, started: nil), 0)
        XCTAssertNil(t.current)
        XCTAssertEqual(t.with("step", "x", SpanAttributes()) { 7 }, 7)
        XCTAssertThrowsError(try t.with("step", "x", SpanAttributes()) { throw SwilError.paused })
    }
}
