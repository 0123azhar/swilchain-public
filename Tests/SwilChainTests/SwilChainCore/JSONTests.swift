// JSON.parse refuses truncated input, anything after the value, and nesting deep enough to overflow a thread's stack.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest

final class JSONTests: XCTestCase {
    func testTruncatedOrTrailingInputIsRefused() {
        // One labelled case per input, so one regression cannot hide behind another.
        let refused: [(String, String)] = [
            ("truncated object", "{\"a\":"), ("truncated array", "[1,"), ("unterminated string", "\"abc"),
            ("missing colon", "{\"a\" 1}"), ("array suffix", "[1]x"), ("suffix after whitespace", "[1] x"),
            ("extra object brace", "{\"a\":1}}"), ("truncated literal", "tru"), ("lone minus", "-"), ("bare exponent", "1e"),
            ("empty object member", "{,}"), ("empty array member", "[,]"), ("short unicode escape", "\"\\u12\""),
            ("two values", "1 2"), ("empty", ""), ("whitespace only", "  "),
        ]
        for (name, text) in refused { XCTAssertNil(JSON.parse(text), "\(name): \(text)") }
    }

    func testCompleteValuesStillParse() {
        XCTAssertEqual(JSON.parse(" {\"a\": [1, true, null]}\n"), ["a": [1, true, nil]])
        XCTAssertEqual(JSON.parse("null"), .null)
        XCTAssertEqual(JSON.parse("\"x\"\t"), "x")
        XCTAssertEqual(JSON.parse("-Infinity"), .double(-.infinity))
    }

    func testNestingIsBoundedWithoutOverflowingASmallStack() {
        // Run on a thread with a 512 KB stack (a secondary thread's default) to prove the bound is low enough to be safe there.
        var atLimit: JSON?, overLimit: JSON? = .null, hostile: JSON? = .null, mixed: JSON? = .null
        let done = DispatchSemaphore(value: 0)
        let t = Thread {
            let n = JSON.maxDepth
            atLimit = JSON.parse(String(repeating: "[", count: n) + String(repeating: "]", count: n))
            overLimit = JSON.parse(String(repeating: "[", count: n + 1) + String(repeating: "]", count: n + 1))
            hostile = JSON.parse(String(repeating: "[", count: 1_000_000))
            mixed = JSON.parse(String(repeating: "{\"a\":[", count: 500_000))
            done.signal()
        }
        t.stackSize = 512 * 1024
        t.start()
        XCTAssertEqual(done.wait(timeout: .now() + 30), .success)
        XCTAssertNotNil(atLimit)
        XCTAssertNil(overLimit)
        XCTAssertNil(hostile)
        XCTAssertNil(mixed)
    }

    // A high surrogate followed by an escape that is not a low surrogate used to underflow (lo - 0xdc00) and trap.
    func testLoneHighSurrogateDoesNotCrash() {
        XCTAssertEqual(JSON.parse("\"\\ud800\\u0041\""), .string("\u{fffd}A"))
    }

    // dump() writes Infinity/-Infinity (Python-compatible); parse() must read them back, or an audit chain re-check fails.
    func testInfinityRoundTrips() {
        let v: JSON = ["a": .double(.infinity), "b": .double(-.infinity)]
        XCTAssertEqual(JSON.parse(v.dump()), v)
    }

    func testSiblingContainersDoNotCountAsDepth() {
        let wide = "[" + Array(repeating: "[[1]]", count: JSON.maxDepth * 2).joined(separator: ",") + "]"
        XCTAssertEqual(JSON.parse(wide)?.arr.count, JSON.maxDepth * 2)
    }
}
