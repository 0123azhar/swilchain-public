#if os(macOS)  // these start programs or use the file tools, which iOS does not have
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
        """), ["OK: x.ts: 6 declarations in 11 lines", "1 const quote = /[\"{]/, b = `a ${c(`}`)} {`;", "2-4 async function run(a: string)", "5-10 class Box<T> extends Base",
               "  6 static #n = 1;", "  7-9 async open(a: { b: number }): Promise<void>", "11 interface P"])
    }

    /// The rows of an outline without its first line.
    private func rows(_ name: String, _ text: String) throws -> [String] { Array(try outline(name, text).dropFirst()) }

    func testSwiftThatIsHardToRead() throws {
        XCTAssertEqual(try rows("If.swift", """
        struct A {
        #if os(iOS)
            var body: Int {
        #else
            var body: String {
        #endif
                1
            }
            func after() {}
        }
        struct B {}
        """), ["1-10 struct A", "  3 var body: Int", "  5-8 var body: String", "  9 func after()", "11 struct B"], "a brace that opens in both branches")
        XCTAssertEqual(try rows("Attributes.swift", """
        @Suite(.tags(.a, .b)) struct T {
            @Option(help: Help("x (y)")) var name: String
            @objc(run:) private(set) static var run = 1
            override class func make() {}
        }
        """), ["1-5 struct T", "  2 var name: String", "  3 private(set) static var run = 1", "  4 override class func make()"])
        XCTAssertEqual(try rows("Raw.swift", ##"""
        let quote = #"""#
        let rule = /["{(]+/
        let half = a / b
        func after() {}
        """##), ["1 let quote = #\"\"\"#", "2 let rule = /[\"{(]+/", "3 let half = a / b", "4 func after()"])
    }

    func testTypeScriptThatIsHardToRead() throws {
        XCTAssertEqual(try rows("lines.ts", """
        let a = 1
        async function b() {}
        type C =
          | 'x'
          | 'y'
        export const enum Color { Red }
        const D = () => <Modal id={id} />
        function e(s) { return /[{"]/.test(s) }
        function f() {}
        """), ["1 let a = 1", "2 async function b()", "3-5 type C = | 'x' | 'y'", "6 const enum Color", "7 const D = () => <Modal id=", "8 function e(s)", "9 function f()"])
        XCTAssertEqual(try rows("members.ts", """
        class Box {
          private handle = async (e: Event) => {
            const inner = 1
          }
          count: number = 0
          map<T extends Foo<U>>(a: T): void {
            if (a) { }
          }
          get size() { return 1 }
        }
        declare module "shop" {
          function sell(): void
        }
        declare global {
          interface Window { a: string }
        }
        """), ["1-10 class Box", "  2-4 private handle = async (e: Event) =>", "  5 count: number = 0", "  6-8 map<T extends Foo<U>>(a: T): void", "  9 get size()",
               "11-13 module \"shop\"", "  12 function sell(): void", "14-16 global", "  15 interface Window"])
    }

    // A part of an expression would be taken for all of it.
    func testAnExpressionOverSeveralLinesIsWhole() throws {
        for t in ["let a = b ??\n    c", "let a = b -\n    c", "let a = b\n    ?? c", "let a = b\n    - c", "let a = b as\n    C", "let a = b\n    as? C", "let a = b *\n\n    c", "let a = try\n    b()",
                  "let a = if b { 1 }\n    else { 2 }"] {
            XCTAssertEqual(try rows("x.swift", t + "\nfunc after() {}\n").map { $0.components(separatedBy: " ")[0] }, ["1-\(t.lines.count)", "\(t.lines.count + 1)"], t)
        }
        for t in ["const a = b *\n  c", "const a = b\n  % c", "const a = b\n  -c", "class A\n  extends B {}", "const a = b ?\n  c :\n  d", "const a = b\n  instanceof C", "const a = await\n  b()"] {
            XCTAssertEqual(try rows("x.ts", t + "\nfunction after() {}\n").map { $0.components(separatedBy: " ")[0] }, ["1-\(t.lines.count)", "\(t.lines.count + 1)"], t)
        }
        XCTAssertEqual(try rows("y.swift", "infix operator **\nlet a: [Int]?\nlet b: Set<Int>\nlet c: Int!\nfunc after() {}"),
                       ["1 infix operator **", "2 let a: [Int]?", "3 let b: Set<Int>", "4 let c: Int!", "5 func after()"], "these signs end a line")
    }

    // The comment and the attributes above belong to a declaration, from their first line on.
    func testWhatStandsAboveOverSeveralLines() throws {
        func above(_ name: String, _ text: String) throws -> Int { try outline(name, text, symbol: "page").dropFirst().first.flatMap { Int($0.components(separatedBy: "\t")[0]) } ?? 0 }
        XCTAssertEqual(try above("a.py", "x = 1\n@app.route(\n    '/x',\n)\n# why\n@login\ndef page():\n    pass\n"), 2)
        XCTAssertEqual(try above("a.swift", "let x = 1\n/**\n Shows it.\n\n Twice.\n */\n@available(\n    macOS 15, *\n)\nfunc page() {}\n"), 2)
        XCTAssertEqual(try above("b.swift", "let x = 1 /* one\n two */\nfunc page() {}\n"), 2, "not the line of another declaration")
        XCTAssertEqual(try above("c.swift", "struct A {\n    @State var x = f(\n        1)\n    var page = 2\n}\n"), 4, "the attribute of another declaration")
        XCTAssertEqual(try above("d.swift", String(repeating: "// licence\n", count: 5000) + "func page() {}\n"), 4941, "the declaration itself is always in the answer")
    }

    func testJavaScriptThatLooksLikeSomethingElse() throws {
        for t in ["const s = \"it \\\n { more\"", "function f() { return <a href=\"x\">https://x.y</a> }", "function f(x) { if (x) /a{/.test(y) }", "let j = i++", "let j = i\n++k", "function f() { return (a) / b } // {"] {
            XCTAssertEqual(try rows("x.ts", t + "\nfunction after() {}\n").last, "\(t.lines.count + 1) function after()", t)
        }
        XCTAssertEqual(try rows("x.py", "s = 'it (\\\n more'\ndef after(): pass\n").last, "3 def after(): pass")
        XCTAssertEqual(try rows("y.swift", "enum A { case b, c }\nlet a = f(x) / 2\nfunc after() {}").count, 3)
    }

    func testEnumCases() throws {
        let t = "enum Op: String {\n    /// Plus.\n    case add, sub(a: Int, b: Int)\n    indirect case `in`(Op),\n        out = \"o\"\n    func eval() { switch self { case .add: break } }\n}\nenum Size { case small, large }\n"
        XCTAssertEqual(try rows("Op.swift", t), ["1-7 enum Op: String", "  3 case add, sub(a: Int, b: Int)", "  4-5 indirect case `in`(Op), out = \"o\"", "  6 func eval()", "8 enum Size"])
        for (name, first) in [("Op.add", "Op.swift:3 "), ("Op.sub", "Op.swift:3 "), ("Op.in", "Op.swift:4-5 "), ("out", "Op.swift:4-5 "), ("Size.large", "Op.swift:8 ")] {
            XCTAssertEqual(try outline("Op.swift", t, symbol: name).first?.hasPrefix("OK: " + first), true, name)
        }
        XCTAssertEqual(try outline("Op.swift", t, symbol: "Op.b"), ["FAIL: Op has no b in Op.swift; it has add, sub, in, out, eval"])
        XCTAssertEqual(try outline("Op.swift", t, symbol: "Size.all").first?.hasPrefix("FAIL"), true)
    }

    func testMarkdownFences() throws {
        XCTAssertEqual(try rows("f.md", """
        # A
        ```npm i```
        ## B ##
        ````md
        ```
        # no
        ```
        ````
        ## C
        """), ["1-9 A", "  3-8 B", "  9 C"])
    }

    // A link can point at anything on the Mac, and an answer that leaves a file out must say so.
    func testAFolderStaysInItsRootAndNamesWhatItCannotRead() throws {
        let outside = Files.join(NSTemporaryDirectory(), "outline-\(UUID().uuidString).swift")
        try Files.write(outside, "func secret() {}\n")
        defer { try? FileManager.default.removeItem(atPath: outside) }
        try Files.write(Files.join(tmp, "a.swift"), "func a() {}\n")
        try FileManager.default.createSymbolicLink(atPath: Files.join(tmp, "link.swift"), withDestinationPath: outside)
        try Data([0xff, 0xfe, 0x00, 0xd8]).write(to: URL(fileURLWithPath: Files.join(tmp, "b.swift")))
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: tmp)))
        XCTAssertEqual(try reg.invoke("file_outline", [:]), "OK: 1 file with declarations\na.swift (1 lines): func a\nnot read (too large or not UTF-8): b.swift")
        XCTAssertEqual(try reg.invoke("file_outline", ["symbol": "secret"]), "FAIL: nothing is called secret in this folder\nnot read (too large or not UTF-8): b.swift")
    }

    func testAnExtensionOfANestedTypeIsFoundByItsWholeName() throws {
        try Files.write(Files.join(tmp, "Shop.swift"), shop)
        let r = try ToolRegistry(AgentFiles.tools(Workspace(root: tmp))).invoke("file_outline", ["symbol": "Shop.Size"]).lines
        XCTAssertEqual(r.first, "OK: 2 declarations")
        XCTAssertTrue(r.contains("Shop.swift:25-27 extension Shop.Size: Codable"), r.joined(separator: "\n"))
    }

    func testAFileWithAMergeConflictIsListedOnce() throws {
        func git(_ a: String...) { _ = Sh.run(["git", "-C", tmp, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + a) }
        func commit(_ text: String) throws { try Files.write(Files.join(tmp, "a.swift"), text); git("add", "."); git("commit", "-qm", text) }
        git("init", "-qb", "main"); try commit("func a() {}\n")
        git("checkout", "-qb", "other"); try commit("func b() {}\n")
        git("checkout", "-q", "main"); try commit("func c() {}\n")
        git("merge", "other")
        XCTAssertEqual(Sh.run(["git", "-C", tmp, "ls-files", "-c"]).out.lines.filter { !$0.isEmpty }.count, 3, "git itself names it three times")
        XCTAssertEqual(try ToolRegistry(AgentFiles.tools(Workspace(root: tmp))).invoke("file_outline", [:]).lines.first, "OK: 1 file with declarations")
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
                       String(repeating: "{", count: 200_000), String(repeating: "func a() {\n", count: 20_000), "func a() {}\r\nfunc b() {}\r\n", "struct 🏠 { let 🚪 = 1 }",
                       String(repeating: "#", count: 60_000), String(repeating: ",/[", count: 60_000), String(repeating: ")/", count: 60_000), String(repeating: "a\\\n'", count: 30_000), String(repeating: "'", count: 60_001), "func a() {\n/*\n\r", "let a = \"\"\"\n\r",
                       String(repeating: "@a(", count: 60_000), String(repeating: "public ", count: 60_000), "# a" + String(repeating: " ", count: 60_000) + "b"].enumerated() {
            let started = clock()                       // the time of the processor: a busy Mac makes no text slower
            _ = try outline("s\(k).swift", t)
            _ = try outline("s\(k).swift", t, symbol: "a")
            _ = try outline("s\(k).ts", t)
            _ = try outline("s\(k).py", t)
            _ = try outline("s\(k).md", t)
            XCTAssertLessThan(Double(clock() - started) / Double(CLOCKS_PER_SEC), 5, "text \(k)")
        }
        XCTAssertEqual(try outline("crlf.swift", "func a() {}\r\nfunc b() {}\r\n"), ["OK: crlf.swift: 2 declarations in 2 lines", "1 func a()", "2 func b()"])
        XCTAssertEqual(try outline("e.swift", "struct 🏠 { let 🚪 = 1 }").last, "1 struct 🏠")
    }
}
#endif
