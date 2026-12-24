@_spi(Internal) import SwilChainCore
@testable @_spi(Internal) import SwilChainTools
import XCTest

/// `file_outline` answers "where is it" and "show me this one" for a fraction of what reading the file costs. It works on the text, so these
/// tests are about what fools a reader of text: brackets in strings, declarations in bodies, signatures over several lines.
final class OutlineTests: Base {
    private func outline(_ name: String, _ text: String, symbol: String = "") throws -> [String] {
        try Files.write(Files.join(tmp, name), text)
        return try ToolRegistry(AgentFiles.tools(Workspace(root: tmp))).invoke("file_outline", ["path": J(name), "symbol": J(symbol)]).lines
    }

    private let shop = #"""
    import Foundation

    /// A shop.
    @MainActor public final class Shop: Sendable {
        public static let name = "a { b", brackets = ["{", "\(["}"].joined(separator: "{"))"]   // }
        private var open: Bool { hours > 0 }
        /* { /* nested { */ */
        enum Size { case small, large }

        /// Sells one.
        /// Twice, if asked.
        @discardableResult
        public func sell(_ what: String,
                         twice: Bool = false) throws
            -> Int
        {
            let local = 1
            func inner() {}
            return local
        }
        init?(raw: String) { return nil }
        subscript(_ i: Int) -> Int { i }
    }

    extension Shop.Size: Codable {
        static func == (a: Self, b: Self) -> Bool { true }
    }

    protocol Till {
        var total: Int { get }
        func add(_ n: Int)
        func clear()
    }
    if true {
        let notADeclarationOfTheFile = 1
    }
    let text = """
        func notAFunction() {
        """, last = 2
    """#

    func testDeclarationsWithTheirLines() throws {
        XCTAssertEqual(try outline("Shop.swift", shop), [
            "OK: Shop.swift: 14 declarations in 39 lines",
            "4-23 class Shop: Sendable",
            #"  5 static let name = "a { b", brackets = ["{", "\(["}"].joined(separator: "{"))"]"#,
            "  6 private var open: Bool",
            "  8 enum Size",
            "  13-20 func sell(_ what: String, twice: Bool = false) throws -> Int",
            "  21 init?(raw: String)",
            "  22 subscript(_ i: Int) -> Int",
            "25-27 extension Shop.Size: Codable",
            "  26 static func == (a: Self, b: Self) -> Bool",
            "29-33 protocol Till",
            "  30 var total: Int",
            "  31 func add(_ n: Int)",
            "  32 func clear()",
            #"37-39 let text = """"#,
        ])
    }

    // The comment above belongs to it: it says why. What a body declares for itself is not on the list.
    func testOneDeclarationByName() throws {
        let sell = try outline("Shop.swift", shop, symbol: "Shop.sell")
        XCTAssertEqual(sell.first, "OK: Shop.swift:13-20 func sell(_ what: String, twice: Bool = false) throws -> Int")
        XCTAssertEqual(sell.dropFirst().first, "10\t    /// Sells one.")
        XCTAssertEqual(sell.last, "20\t    }")
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "sell"), sell)
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "SELL()"), sell, "a call as it stands in the code, in any case")
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "brackets").first?.hasPrefix("OK: Shop.swift:5 static let name"), true)
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "last").last, "39\t    \"\"\", last = 2")
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "sel"), ["FAIL: nothing is called sel in Shop.swift; similar: Shop.sell"])
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "Shop.buy"),
                       ["FAIL: Shop has no buy in Shop.swift; it has name, brackets, open, Size, sell, init, subscript"])
        XCTAssertEqual(try outline("Shop.swift", shop, symbol: "zebra"), ["FAIL: nothing is called zebra in Shop.swift"])
    }

    func testPythonGodotScriptAndMarkdown() throws {
        XCTAssertEqual(try outline("a.py", """
        LIMIT = 3
        class A(Base):
            '''def no(): {'''
            @property
            def size(self) -> int:
                def inner(): pass
                return f(1,
        2)

            async def go(self): pass
        def main():
            pass  # {
        """), ["OK: a.py: 5 declarations in 12 lines", "1 LIMIT = 3", "2-10 class A(Base):", "  5-8 def size(self) -> int:", "  10 async def go(self): pass", "11-12 def main():"])
        XCTAssertEqual(try outline("p.gd", "extends Node\nsignal hit(by)\n@export var speed := 4.0\nfunc _ready() -> void:\n\tvar x = 1\n\tpass\n"),
                       ["OK: p.gd: 3 declarations in 6 lines", "2 signal hit(by)", "3 @export var speed := 4.0", "4-6 func _ready() -> void:"])
        let md = "# Title\nx\n## Set up\n```sh\n# a comment\n```\n### Deeper\ny\n## Use\nz\n"
        XCTAssertEqual(try outline("r.md", md), ["OK: r.md: 4 headings in 10 lines", "1-10 Title", "  3-8 Set up", "    7-8 Deeper", "  9-10 Use"])
        XCTAssertEqual(try outline("r.md", md, symbol: "use"), ["OK: r.md:9-10 Use", "9\t## Use", "10\tz"])
    }

    func testJavaScript() throws {
        XCTAssertEqual(try outline("x.ts", """
        const quote = /["{]/, b = `a ${c(`}`)} {`;
        export async function run(a: string) {
          const inner = 1;
        }
        export default class Box<T> extends Base {
          static #n = 1;
          async open(a: { b: number }): Promise<void> {
            if (a) { }
          }
        }
        interface P { a: string }
        """), ["OK: x.ts: 5 declarations in 11 lines", "1 const quote = /[\"{]/, b = `a ${c(`}`)} {`;", "2-4 async function run(a: string)", "5-10 class Box<T> extends Base",
               "  7-9 async open(a: { b: number }): Promise<void>", "11 interface P"])
    }

    func testAFolderAndANameInIt() throws {
        try Files.write(Files.join(tmp, "Sources/Shop.swift"), shop)
        try Files.write(Files.join(tmp, "Sources/B.swift"), "func add() {}\n")
        try Files.write(Files.join(tmp, "notes.txt"), "func add")
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: tmp)))
        XCTAssertEqual(try reg.invoke("file_outline", [:]).lines, [
            "OK: 2 files with declarations", "Sources/B.swift (1 lines): func add", "Sources/Shop.swift (39 lines): class Shop, extension Shop.Size, protocol Till, let text"])
        XCTAssertEqual(try reg.invoke("file_outline", ["symbol": "add"]).lines, [
            "OK: 2 declarations", "Sources/B.swift:1 func add()", "1\tfunc add() {}", "Sources/Shop.swift:31 func add(_ n: Int)", "31\t    func add(_ n: Int)"])
        XCTAssertEqual(try reg.invoke("file_outline", ["path": "Sources", "symbol": "Till.pay"]), "FAIL: Till has no pay in Sources; it has total, add, clear")
        XCTAssertEqual(try reg.invoke("file_outline", ["path": "notes.txt"]), "FAIL: notes.txt: no outline for this kind of file; use file_search and file_read")
        XCTAssertThrowsError(try reg.invoke("file_outline", ["path": "../x"]))
    }

    // A type of a thousand lines is not what was asked for: its outline says which part to ask for next.
    func testALongDeclarationAnswersWithItsOutline() throws {
        let body = (1...300).map { "    func f\($0)() {}" }.joined(separator: "\n")
        let r = try outline("Big.swift", "enum Big {\n\(body)\n}\n", symbol: "Big")
        XCTAssertEqual(r.first, "OK: Big.swift:1-302 enum Big: 302 lines, so its outline; name a member or read the lines you need")
        XCTAssertEqual(r[1], "  2 func f1()")
        XCTAssertEqual(r.last, "... 50 more; name one with symbol")
    }

    // Text that a person or a model wrote can be anything. It must neither crash nor take long.
    func testNoTextIsTooStrange() throws {
        for (k, t) in ["", "}", "}}}\nfunc a() {", "func", "func a(", "\"", "\"\"\"", "#\"", "/*", "let a = \"\\(", String(repeating: "\"\\(", count: 60_000),
                       String(repeating: "{", count: 200_000), String(repeating: "func a() {\n", count: 20_000), "func a() {}\r\nfunc b() {}\r\n", "struct 🏠 { let 🚪 = 1 }"].enumerated() {
            let started = Date()
            _ = try outline("s\(k).swift", t)
            _ = try outline("s\(k).ts", t)
            _ = try outline("s\(k).py", t)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, "text \(k)")
        }
        XCTAssertEqual(try outline("crlf.swift", "func a() {}\r\nfunc b() {}\r\n"), ["OK: crlf.swift: 2 declarations in 2 lines", "1 func a()", "2 func b()"])
        XCTAssertEqual(try outline("e.swift", "struct 🏠 { let 🚪 = 1 }").last, "1 struct 🏠")
    }
}
