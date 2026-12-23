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

    struct Renamed: ToolArguments {
        var cityName: String
        var count: Int
        var inner: Inner
        var counts: [Int]?
        enum CodingKeys: String, CodingKey { case cityName = "city_name", count, inner, counts }
        // Keyed by the argument's JSON name, which CodingKeys sets; "cityName" names no argument and is ignored.
        static let argumentInfo: [String: ArgumentInfo] = ["cityName": .init("ignored", maxLength: 1), "city_name": .init("City", maxLength: 4),
                                                           "count": .init("How many", range: 1...5)]
    }

    struct Inner: ToolArguments {
        var n: Int
        static let argumentInfo: [String: ArgumentInfo] = ["n": .init("Inner count", range: 1...3)]
    }

    // The advertised names, required list and types agree with what decoding accepts, and a value that is not an integer
    // names its field like every other decoding failure.
    func testAdvertisedKeysAndDecodingAgree() async {
        let tool = TypedTool(name: "r", description: "") { (a: Renamed) in "OK: \(a.cityName) \(a.count) \(a.inner.n) \(a.counts ?? [])" }
        let s = tool.inputSchema.json
        XCTAssertEqual(Set(s["properties"].obj.keys), ["city_name", "count", "inner", "counts"])
        XCTAssertEqual(Set(s["required"].strings), ["city_name", "count", "inner"])
        XCTAssertEqual(s["properties"]["city_name"], ["type": "string", "description": "City"])
        XCTAssertEqual(s["properties"]["inner"]["properties"]["n"], ["type": "integer", "description": "Inner count"])
        let call = { (args: JSON) async -> String in
            if let m = ToolDispatch.missing(tool, args) { return "FAIL: missing argument '\(m)'" }
            do { return try await tool.call(ToolDispatch.bounded(tool, args)) } catch { return "FAIL: \(error)" }
        }
        let good: JSON = ["city_name": "Oslo", "count": 9, "inner": ["n": 99], "zzz": true]
        let ok = await call(good)
        XCTAssertEqual(ok, "OK: Oslo 5 99 []")        // top-level range clamps; a nested type's range does not; unknown keys ignored
        var a = good
        a["count"] = .double(2)
        let integral = await call(a)
        XCTAssertEqual(integral, "OK: Oslo 2 99 []")
        let cases: [(String, JSON, String)] = [
            ("fraction", .double(2.5), "FAIL: count: expected an integer"), ("past Int", .double(1e20), "FAIL: count: expected an integer"),
        ]
        for (name, value, expected) in cases {
            a = good
            a["count"] = value
            let r = await call(a)
            XCTAssertEqual(r, expected, name)
        }
        a = good
        a["inner"] = ["n": .double(1.5)]
        let nested = await call(a)
        XCTAssertEqual(nested, "FAIL: inner.n: expected an integer")
        a = good
        a["counts"] = [1, .double(0.5)]
        let element = await call(a)
        XCTAssertEqual(element, "FAIL: counts[1]: expected an integer")
        a = good
        a["city_name"] = "Bergen"
        let long = await call(a)
        XCTAssertEqual(long, "FAIL: city_name is 6 characters; at most 4")
    }

    struct Booking: ToolArguments {
        var rooms: [Room]
        struct Room: ToolArguments { var from: Date, to: Date? }
    }

    // A date in another form was "arguments: Expected date string to be ISO8601-formatted.", which names none of the dates.
    func testAWrongDateNamesItsField() throws {
        let from: JSON = "2026-01-02T00:00:00Z"
        XCTAssertEqual(try TypedTool<Booking>.decode(["rooms": [["from": from, "to": .null], ["from": "2026-01-02T01:00:00+01:00"]]]).rooms.map(\.from.timeIntervalSince1970),
                       [1_767_312_000, 1_767_312_000])
        for wrong: JSON in ["2026-01-05", "tomorrow", "", 1_767_312_000] {
            XCTAssertThrowsError(try TypedTool<Booking>.decode(["rooms": [["from": from], ["from": from, "to": wrong]]])) {
                XCTAssertEqual("\($0)", "rooms[1].to: expected an ISO 8601 date and time, such as 2026-01-31T09:30:00Z")
            }
        }
    }

    struct Wide: ToolArguments {
        var a: Int64
        var z: Int
    }

    // A valid Int64 beyond 9e18 is not blamed for a fraction in another field.
    func testAnIntegerErrorNamesTheFieldThatHoldsAFraction() throws {
        XCTAssertEqual(try TypedTool<Wide>.decode(["a": .double(9e18), "z": 1]).a, 9_000_000_000_000_000_000)
        XCTAssertThrowsError(try TypedTool<Wide>.decode(["a": .double(9e18), "z": .double(2.5)])) {
            XCTAssertEqual("\($0)", "z: expected an integer")
        }
    }
}
