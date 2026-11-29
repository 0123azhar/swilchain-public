// TypedTool: schemas derived from Decodable types, decoding with field-named errors, and bounds from ArgumentInfo.
@_spi(Internal) import SwilChainCore
import XCTest

final class TypedToolTests: XCTestCase {
    enum Units: String, Decodable, CaseIterable, Sendable { case metric, imperial }

    struct Stop: ToolArguments {
        var place: String
        var nights: Int?
        static let argumentInfo: [String: ArgumentInfo] = ["place": "Where to stay"]
    }

    struct Trip: ToolArguments {
        var city: String
        var days: Int?
        var units: Units
        var stops: [Stop]
        var tags: [String]?
        var budget: Double
        var flexible: Bool
        var start: Date
        var site: URL?
        static let argumentInfo: [String: ArgumentInfo] = ["city": .init("City name", maxLength: 20), "days": .init("Days ahead", range: 1...14)]
    }

    final class Tree: Decodable, @unchecked Sendable {   // unchecked: immutable after decoding
        let name: String
        let children: [Tree]
        let parent: Tree?
    }

    func testSchemaComesFromTheType() {
        let s = JSONSchema(for: Trip.self).json
        XCTAssertEqual(s["type"], "object")
        XCTAssertEqual(Set(s["required"].strings), ["city", "units", "stops", "budget", "flexible", "start"])
        let p = s["properties"]
        XCTAssertEqual(p["city"], ["type": "string", "description": "City name"])
        XCTAssertEqual(p["days"], ["type": "integer", "description": "Days ahead"])
        XCTAssertEqual(p["units"], ["type": "string", "enum": ["metric", "imperial"]])
        XCTAssertEqual(p["stops"]["type"], "array")
        XCTAssertEqual(p["stops"]["items"]["properties"]["place"], ["type": "string", "description": "Where to stay"])
        XCTAssertEqual(p["stops"]["items"]["required"], ["place"])
        XCTAssertEqual(p["tags"], ["type": "array", "items": ["type": "string"]])
        XCTAssertEqual(p["budget"], ["type": "number"])
        XCTAssertEqual(p["flexible"], ["type": "boolean"])
        XCTAssertEqual(p["start"], ["type": "string", "format": "date-time"])
        XCTAssertEqual(p["site"], ["type": "string", "format": "uri"])

        let tree = JSONSchema(for: Tree.self).json                     // recursive types stop at the depth limit
        XCTAssertEqual(tree["required"], ["name", "children"])
        XCTAssertEqual(tree["properties"]["children"]["items"]["properties"]["name"], ["type": "string"])
    }

    func testCallsDecodeArgumentsAndNameTheFieldThatDoesNot() async throws {
        let tool = TypedTool(name: "plan", description: "Plan a trip", hints: ToolHints(readOnly: true)) { (t: Trip) in
            "OK: \(t.city) \(t.days ?? 1)d \(t.units.rawValue) \(t.stops.map(\.place).joined(separator: ",")) \(Int(t.start.timeIntervalSince1970))"
        }
        XCTAssertEqual(tool.params.first { $0.name == "days" }?.range, 1...14)
        XCTAssertEqual(tool.params.first { $0.name == "city" }?.maxLength, 20)
        XCTAssertEqual(tool.params.first { $0.name == "tags" }?.required, false)
        let good: JSON = ["city": "Oslo", "days": 99, "units": "metric", "stops": [["place": "Bergen"]], "budget": 900, "flexible": true,
                          "start": "2026-01-02T00:00:00Z"]
        let call = { (args: JSON) async -> String in                              // ToolAgent's dispatch path
            if let m = ToolDispatch.missing(tool, args) { return "FAIL: missing argument '\(m)'" }
            do { return try await tool.call(ToolDispatch.bounded(tool, args)) } catch { return "FAIL: \(error)" }
        }
        let ok = await call(good)
        XCTAssertEqual(ok, "OK: Oslo 14d metric Bergen 1767312000")              // days clamped by its range at dispatch
        var bad = good
        bad["units"] = "kelvin"
        let badUnits = await call(bad)
        XCTAssertTrue(badUnits.hasPrefix("FAIL: units: "), badUnits)
        bad = good
        bad["stops"] = [["nights": 2]]
        let missing = await call(bad)
        XCTAssertEqual(missing, "FAIL: missing argument 'stops[0].place'")
        bad = good
        bad["budget"] = "lots"
        let mismatch = await call(bad)
        XCTAssertEqual(mismatch, "FAIL: budget: expected Double")
        bad = good
        bad["city"] = .string(String(repeating: "x", count: 21))
        let long = await call(bad)
        XCTAssertEqual(long, "FAIL: city is 21 characters; at most 20")
        let none = await call(["units": "metric"])
        XCTAssertEqual(none, "FAIL: missing argument 'city'")
    }
}
