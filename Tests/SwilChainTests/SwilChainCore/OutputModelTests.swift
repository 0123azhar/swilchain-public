// OutputModel: the strict schema providers are asked for, and the lenient read of saved and received answers.
@_spi(Internal) import SwilChainCore
import XCTest

final class OutputModelTests: XCTestCase {
    static let tag = OutputModel("Tag", [OutputField("label", .str), OutputField("kind", .lit(["a", "b"]))])
    static let answer = OutputModel("Answer", [OutputField("summary", .str, "One line"), OutputField("ok", .bool, fallback: true),
                                               OutputField("tags", .list(.model(tag))), OutputField("notes", .list(.str), fallback: [])],
                                    doc: "Top")

    // Every field is required (fallback or not), extra properties are refused at every level, no defaults are sent.
    func testStrictSchemaListsEveryFieldAndNoExtras() {
        XCTAssertEqual(Self.answer.strictSchema().dump(), #"{"additionalProperties":false,"description":"Top","properties":{"#
            + #""notes":{"items":{"type":"string"},"type":"array"},"ok":{"type":"boolean"},"summary":{"description":"One line","type":"string"},"#
            + #""tags":{"items":{"additionalProperties":false,"properties":{"kind":{"enum":["a","b"],"type":"string"},"label":{"type":"string"}},"#
            + #""required":["label","kind"],"type":"object"},"type":"array"}},"required":["summary","ok","tags","notes"],"type":"object"}"#)
    }

    func testValidateFillsFallbacksDropsUnknownKeysAndNamesTheBadField() throws {
        // An answer saved before `ok` and `notes` existed still reads.
        XCTAssertEqual(try Self.answer.validate(["summary": "s", "tags": []]), ["summary": "s", "ok": true, "tags": [], "notes": []])
        // Unknown keys are dropped at every level (the strict schema forbade them; a saved answer may still have them).
        let extra: JSON = ["summary": "s", "ok": false, "tags": [["label": "x", "kind": "a", "extra": 1]], "notes": ["n"], "zzz": 1]
        XCTAssertEqual(try Self.answer.validate(extra), ["summary": "s", "ok": false, "tags": [["label": "x", "kind": "a"]], "notes": ["n"]])
        let bad: [(JSON?, String)] = [
            (["summary": "s", "tags": [["label": "x", "kind": "a"], ["label": 3, "kind": "a"]]], "tags[1].label: expected a string"),
            (["summary": "s", "tags": [["label": "x", "kind": "c"]]], "tags[0].kind: expected one of a, b"),
            (["summary": "s", "tags": [["label": "x"]]], "tags[0].kind: field required"),
            (["summary": "s", "tags": ["x"]], "tags[0]: expected an object"),
            (["summary": "s", "tags": [], "notes": ["a", 1]], "notes[1]: expected a string"),
            (["tags": []], "summary: field required"),
            (["summary": nil, "tags": []], "summary: expected a string"),            // null is a value, not an omission
            (nil, "Answer: expected an object"), ([1], "Answer: expected an object"),
        ]
        for (value, message) in bad {
            XCTAssertThrowsError(try Self.answer.validate(value)) { XCTAssertEqual("\($0)", "\(SwilError.value(message))", message) }
        }
    }
}
