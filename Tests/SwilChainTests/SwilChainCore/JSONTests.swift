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

    // RFC 8259 section 6: number = [ "-" ] ( "0" / digit1-9 *DIGIT ) [ "." 1*DIGIT ] [ ( "e" / "E" ) [ "-" / "+" ] 1*DIGIT ].
    // The one extension is NaN, Infinity and -Infinity, which dump() and the earlier Python engine write into stored records.
    func testNumberGrammarFollowsRFC8259WithTheNonfiniteExtension() {
        let accepted: [(String, String, JSON)] = [
            ("zero", "0", 0), ("negative zero integer", "-0", 0), ("integer", "10", 10), ("negative", "-12", -12),
            ("fraction", "1.5", .double(1.5)), ("zero fraction", "0.5", .double(0.5)), ("negative zero", "-0.0", .double(-0.0)),
            ("exponent", "1e5", .double(1e5)), ("upper exponent with plus", "1E+5", .double(1e5)), ("negative exponent", "1e-05", .double(1e-5)),
            ("fraction and exponent", "-2.5e3", .double(-2500)), ("largest Int", "9223372036854775807", .int(.max)),
            ("past Int becomes Double", "9223372036854775808", .double(9223372036854775808)),
            ("overflow is infinite (as Python reads it)", "1e400", .double(.infinity)), ("Infinity", "Infinity", .double(.infinity)),
            ("-Infinity", "-Infinity", .double(-.infinity)), ("number in array", "[0,-1,2e2]", [0, -1, .double(200)]),
        ]
        for (name, text, value) in accepted { XCTAssertEqual(JSON.parse(text), value, "\(name): \(text)") }
        XCTAssertTrue(JSON.parse("NaN")?.optDbl?.isNaN == true, "NaN")
        let refused: [(String, String)] = [
            ("leading plus", "+1"), ("leading zero", "01"), ("double zero", "00"), ("negative leading zero", "-01"),
            ("empty fraction", "1."), ("empty fraction before exponent", "1.e5"), ("no integer part", ".5"), ("negative without integer", "-.5"),
            ("empty exponent", "1e"), ("signed empty exponent", "1e+"), ("lone minus", "-"), ("double minus", "--1"), ("inner minus", "1-2"),
            ("trailing plus", "1+"), ("hex", "0x10"), ("leading zero in array", "[01]"), ("no integer part in object", #"{"a":.5}"#),
            ("plus Infinity", "+Infinity"), ("lower-case nan", "nan"), ("lower-case inf", "inf"),
        ]
        for (name, text) in refused { XCTAssertNil(JSON.parse(text), "\(name): \(text)") }
    }

    func testUnicodeEscapes() {
        let accepted: [(String, String, String)] = [
            ("ASCII", #""\u0041""#, "A"), ("upper-case hex", #""\u00C9""#, "\u{C9}"), ("surrogate pair", #""\ud83d\ude00""#, "\u{1F600}"),
            ("escaped NUL", #""a\u0000b""#, "a\u{0}b"), ("solidus", #""\/""#, "/"),
            ("lone low surrogate", #""\ude00""#, "\u{fffd}"), ("lone high surrogate at end", #""\ud83d""#, "\u{fffd}"),
        ]
        for (name, text, value) in accepted { XCTAssertEqual(JSON.parse(text), .string(value), "\(name): \(text)") }
        let refused: [(String, String)] = [
            ("plus sign in escape", #""\u+041""#), ("minus sign in escape", #""\u-000""#), ("space in escape", #""\u 041""#),
            ("non-hex digit", #""\u00g1""#), ("short escape", #""\u41""#),
        ]
        for (name, text) in refused { XCTAssertNil(JSON.parse(text), "\(name): \(text)") }
    }

    // dump() writes what Python's json.dumps(v, sort_keys=True, separators=(",", ":")) writes (measured with Python 3), and
    // parse() reads it back: stored digests and the audit hash chain depend on both.
    func testDumpMatchesPythonAndRoundTrips() {
        let python = #"{"big":1000000000000000.0,"exp":1e-05,"inf":Infinity,"n":[1,2.5,1e+16],"nan":NaN,"neg":-Infinity,"nz":-0.0}"#
        var v: JSON = ["big": .double(1e15), "exp": .double(1e-5), "inf": .double(.infinity), "n": [1, .double(2.5), .double(1e16)],
                       "nan": .double(.nan), "neg": .double(-.infinity), "nz": .double(-0.0)]
        XCTAssertEqual(v.dump(), python)
        let back = JSON.parse(python)
        XCTAssertEqual(back?.dump(), python)
        XCTAssertTrue(back?["nan"].optDbl?.isNaN == true)
        v["nan"] = nil
        var b = back
        b?["nan"] = nil
        XCTAssertEqual(b, v)
        let text = "a\u{0}b\u{1F600}é\u{7f}\u{2028}"
        XCTAssertEqual(JSON.string(text).dump(), #""a\u0000b\ud83d\ude00\u00e9\u007f\u2028""#)
        XCTAssertEqual(JSON.parse(JSON.string(text).dump()), .string(text))
    }

    func testSiblingContainersDoNotCountAsDepth() {
        let wide = "[" + Array(repeating: "[[1]]", count: JSON.maxDepth * 2).joined(separator: ",") + "]"
        XCTAssertEqual(JSON.parse(wide)?.arr.count, JSON.maxDepth * 2)
    }
}
