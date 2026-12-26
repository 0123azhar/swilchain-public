// Where things are in a source file: its declarations and the lines each one takes, read from the text without a compiler.
#if os(macOS)  // git, grep, a terminal and the sandbox are programs, and iOS lets no app start one
@_spi(Internal) import SwilChainCore
import Foundation

/// The declarations of one file (Swift, JavaScript, TypeScript, Python, GDScript) or the headings of a Markdown file. Strings and comments are
/// blanked out first. Brackets then say where a declaration ends, in Python and GDScript the indentation. What a function declares for itself
/// is left out.
struct Outline {
    struct Item {
        /// `names` has more than one entry for `let a = 1, b = 2`. `owner` is the path of the type around it: "Shop.Size".
        let kind: String, names: [String], owner: String, depth: Int, lines: ClosedRange<Int>, head: String
        var paths: [String] { names.map { owner.isEmpty ? $0 : owner + "." + $0 } }
        var place: String { lines.count == 1 ? "\(lines.lowerBound)" : "\(lines.lowerBound)-\(lines.upperBound)" }
    }
    enum Language { case swift, js, python, gdscript, markdown }

    /// The file's own lines, without line ends. Line 1 is `lines[0]`.
    let lines: [String], language: Language
    private(set) var items: [Item] = []

    private static let maxNesting = 16
    private var code: [String] = []              // the lines with strings and comments blanked out
    private var depth: [Int] = []                // open brackets at the start of each line
    private var inString: [Bool] = [], inComment: [Bool] = []            // whether the end of the line lies in one

    static func language(_ path: String) -> Language? {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift": .swift
        case "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx": .js
        case "py": .python
        case "gd": .gdscript
        case "md", "markdown": .markdown
        default: nil
        }
    }

    init(_ text: String, _ language: Language) {
        self.language = language
        let bytes = Array(text.utf8)
        lines = Self.split(bytes)
        if language == .markdown { items = Self.headings(lines); return }
        var blank = Blanked(bytes, language)
        blank.run()
        code = Array(Self.split(blank.out).prefix(lines.count))        // a last line of one \r in a comment has a space here and is none in `lines`
        inString = blank.inString
        inComment = blank.inComment
        var d = 0, branches: [Int] = []
        for s in code {
            depth.append(d)
            switch language == .swift ? Self.directive(s) : "" {               // each branch of #if starts where the #if stood
            case "#if": branches.append(d)
            case "#else", "#elseif": d = branches.last ?? d
            case "#endif": _ = branches.popLast()
            default: d += Self.opened(s)
            }
        }
        depth.append(d)
        find()
    }

    /// How many more brackets a line opens than it closes.
    private static func opened(_ s: String) -> Int {
        s.utf8.reduce(0) { "{([".utf8.contains($1) ? $0 + 1 : "})]".utf8.contains($1) ? $0 - 1 : $0 }
    }

    private static func directive(_ s: String) -> String {
        let t = s.trimmed
        return t.hasPrefix("#") ? String(t.prefix { !$0.isWhitespace && $0 != "(" }) : ""
    }

    private static func split(_ bytes: [UInt8]) -> [String] {
        var all = bytes.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self) }
        if all.last == "" { all.removeLast() }
        return all
    }

    // MARK: Declarations

    private static let name = #"\s+\(?`?([^\s\w(`]+|[^\s(:<{=,;?!`]+)"#
    private static let swift = Rx(#"^(?:(init|deinit|subscript)\b|(actor|class|struct|enum|extension|protocol|func|var|let|typealias|associatedtype|macro|precedencegroup|operator)\#(name))"#)
    private static let enumCase = Rx(#"^case\s+`?(\w+)"#), moreCases = Rx(#",\s*`?(\w+)"#)
    private static let js = Rx(#"^(?:(class|interface|enum|namespace|module|type|function|const|let|var)\b\s*\*?\s*([\w$.]+|"+)|(global)\s*\{)"#)
    private static let member = Rx(#"^\*?\s*(#?[\w$]+)\s*[?!]?\s*(.?)"#)
    private static let python = Rx(#"^\s*(?:async\s+)?(class|def)\s+(\w+)"#), pythonValue = Rx(#"^(\w+)\s*(?::[^=]*)?=(?!=)"#)
    private static let gdscript = Rx(#"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:static\s+)?(class_name|class|func|signal|enum|var|const)\s+(\w+)"#)
    private static let containers: Set<String> = ["actor", "class", "struct", "enum", "extension", "protocol", "namespace", "module", "global"]
    private static let values: Set<String> = ["var", "let", "const", "field"]
    private static let more = Rx(#",\s*`?(\w+)`?\s*[:=](?!=)"#)
    /// Words that can stand before a declaration. A heading leaves out those that say who may use it.
    private static let visible: Set<String> = ["public", "internal", "open", "package", "final", "export", "default", "declare"]
    private static let modifiers: [Language: Set<String>] = [
        .swift: visible.subtracting(["export", "default", "declare"]).union(["private", "fileprivate", "static", "class", "override", "mutating", "nonmutating", "nonisolated", "isolated", "lazy",
            "weak", "unowned", "indirect", "convenience", "required", "dynamic", "infix", "prefix", "postfix", "consuming", "borrowing", "distributed"]),
        .js: ["export", "default", "declare", "public", "private", "protected", "static", "readonly", "override", "abstract", "async", "get", "set", "accessor", "const"],
    ]

    /// Skips the attributes and modifiers at the start of a line. `at` is the byte where the declaration itself begins, `kept` what a heading shows
    /// of them. A word is a modifier only when another one follows it: `class func a()`, but `class A` and a method called `get()`.
    private func start(_ s: String) -> (at: Int, kept: [String]) {
        let t = Array(s.utf8), words = Self.modifiers[language] ?? []
        var k = 0, kept: [String] = []
        func word(_ from: Int) -> Int { var e = from; while e < t.count, t[e] == 95 || t[e] == 36 || t[e] == 46 || t[e] >= 128 || isalnum(Int32(t[e])) != 0 { e += 1 }; return e }
        func brackets(_ from: Int) -> Int {
            guard from < t.count, t[from] == UInt8(ascii: "(") else { return from }
            var e = from, d = 0
            repeat { if t[e] == UInt8(ascii: "(") { d += 1 } else if t[e] == UInt8(ascii: ")") { d -= 1 }; e += 1 } while d > 0 && e < t.count
            return e
        }
        while true {
            while k < t.count, t[k] == 32 || t[k] == 9 { k += 1 }
            guard k < t.count else { return (k, kept) }
            if t[k] == UInt8(ascii: "@") { k = brackets(word(k + 1)); continue }
            let e = word(k), w = String(decoding: t[k..<e], as: UTF8.self)
            guard words.contains(w) else { return (k, kept) }
            var next = language == .swift ? brackets(e) : e
            let end = next
            while next < t.count, t[next] == 32 || t[next] == 9 { next += 1 }
            let following = String(decoding: t[next..<word(next)], as: UTF8.self), sign = next < t.count ? t[next] : 0
            guard next > e, !following.isEmpty || sign == UInt8(ascii: "@") || language == .js && "#*[".utf8.contains(sign) else { return (k, kept) }
            if w == "class", !["func", "var", "let", "subscript"].contains(following), !words.contains(following) { return (k, kept) }
            if w == "const", following != "enum" { return (k, kept) }
            if !Self.visible.contains(w) { kept.append(String(decoding: t[k..<end], as: UTF8.self)) }
            k = end
        }
    }

    private var indented: Bool { language == .python || language == .gdscript }

    private func swift(_ s: String) -> (kind: String, name: String)? { Self.swift.first(s).map { $0[1].isEmpty ? ($0[2], $0[3]) : ($0[1], $0[1]) } }

    private func declaration(_ l: Int, _ at: Int, in kind: String) -> (kind: String, name: String)? {
        let s = String(decoding: code[l].utf8.dropFirst(at), as: UTF8.self)
        switch language {
        case .swift: return kind == "enum" ? Self.enumCase.first(s).map { ("case", $0[1]) } ?? swift(s) : swift(s)
        case .js:
            if let m = Self.js.first(s) {
                if m[1].isEmpty { return (m[3], m[3]) }
                guard m[2].hasPrefix("\"") else { return (m[1], m[2]) }                  // module "x"
                return (m[1], lines[l].components(separatedBy: CharacterSet(charactersIn: "\"'")).dropFirst().first ?? "")
            }
            guard kind == "class", let m = Self.member.first(s) else { return nil }
            if m[2] == "<" || m[2] == "(" { return ("function", m[1]) }
            return ["", "=", ":", ";"].contains(m[2]) ? ("field", m[1]) : nil
        case .python: return Self.python.first(s).map { ($0[1], $0[2]) } ?? (kind.isEmpty ? Self.pythonValue.first(s).map { ("var", $0[1]) } : nil)
        case .gdscript: return Self.gdscript.first(s).map { ($0[1], $0[2]) }
        case .markdown: return nil
        }
    }

    private mutating func find() {
        var open: [(item: Item, depth: Int)] = [], l = 0        // the types around line l
        while l < code.count {
            while let t = open.last, t.item.lines.upperBound < l + 1 { open.removeLast() }
            let around = open.last, (at, kept) = indented ? (0, []) : start(code[l])
            guard !blank(l), l == 0 || !inString[l - 1], depth[l] == (indented ? 0 : around.map { $0.depth + 1 } ?? 0),
                  let d = declaration(l, at, in: around?.item.kind ?? "") else { l += 1; continue }
            let end = indented ? endByIndent(l) : endByBrackets(l), value = Self.values.contains(d.kind)
            let names = [d.name] + (value && !indented && d.kind != "field" ? alsoNamed(l...end, Self.more) : d.kind == "case" ? alsoNamed(l...end, Self.moreCases) : [])
            let item = Item(kind: d.kind, names: names, owner: around?.item.paths.first ?? "", depth: open.count, lines: l + 1...end + 1, head: head(l...end, value: value, at, kept))
            items.append(item)
            if Self.containers.contains(d.kind), open.count < Self.maxNesting { open.append((item, depth[l])); l += 1 } else { l = end + 1 }
        }
    }

    private func blank(_ l: Int) -> Bool { code[l].allSatisfy(\.isWhitespace) }

    /// A line that ends like this has a next one: a comma, or an operator with a space before it. `Int?` and `Set<Int>` are complete.
    private static let unfinished = Rx(#"(?:[=,:]|(?<!\+)\+|->|&&|\|\||(?:^|\s)(?!/>|--$|\+\+$)[-+*/%=<>&|^~?!.]+|\b(?:as[?!]?|is|in|try[?!]?|await|new|typeof|instanceof|extends|implements))$"#)
    private static let goesOnSwift = Rx(#"^(?:[{.,=?:+]|->|&&|\|\||[-*/%<>&|^~!]+\s|(?:where|throws|async|rethrows|as[?!]?|is|else)\b)"#)
    private static let goesOn = Rx(#"^(?!\+\+|--)(?:[{.,=?:+|&%^>-]|[*/<]\s|(?:extends|implements|instanceof|in|as|satisfies)\s)"#)
    private static let isOperator = Rx(#"\boperator\s"#)

    /// The first line after which every bracket is closed again and nothing goes on: neither this line nor the next one says so.
    private func endByBrackets(_ start: Int) -> Int {
        let swift = language == .swift
        var tail = ""
        for l in start..<code.count {
            if swift, l > start, depth[l + 1] <= depth[start], ["#else", "#elseif", "#endif"].contains(Self.directive(code[l])) { return l - 1 }
            if !blank(l) { tail = code[l].trimmed }
            if inString[l] || depth[l + 1] > depth[start] { continue }
            if depth[l + 1] < depth[start] { return l }
            let next = code[(l + 1)...].prefix(8).first { !$0.allSatisfy(\.isWhitespace) }?.trimmed ?? ""
            if !Self.isOperator.test(code[start]), Self.unfinished.test(tail) || (swift ? Self.goesOnSwift : Self.goesOn).test(next) { continue }
            return l
        }
        return code.count - 1
    }

    /// The last line before the next one that is not further in.
    private func endByIndent(_ start: Int) -> Int {
        func indent(_ l: Int) -> Int { code[l].prefix { $0 == " " || $0 == "\t" }.count }
        let own = indent(start)
        var last = start
        for l in (start + 1)..<max(start + 1, code.count) where !blank(l) {
            if depth[l] == 0, !inString[l - 1], indent(l) <= own { break }
            last = l
        }
        return last
    }

    /// `b` in `let a = 1, b = 2` and in `case a, b`.
    private func alsoNamed(_ r: ClosedRange<Int>, _ more: Rx) -> [String] {
        var d = 0, flat = ""
        for c in code[r].joined(separator: " ").unicodeScalars {
            if "{([".unicodeScalars.contains(c) { d += 1 } else if "})]".unicodeScalars.contains(c) { d -= 1 } else if d == 0 { flat.unicodeScalars.append(c) }
        }
        return more.all(flat).map { $0[1] }
    }

    /// The declaration as it is written, without its body, on one line. Of a value only the first line.
    private func head(_ r: ClosedRange<Int>, value: Bool, _ at: Int, _ kept: [String]) -> String {
        var parts = kept, d = 0
        scan: for l in r.prefix(value ? 1 : 20) {
            let from = l == r.lowerBound ? at : 0, own = Array(lines[l].utf8.dropFirst(from)), code = String(decoding: code[l].utf8.dropFirst(from), as: UTF8.self)
            for (k, b) in code.utf8.enumerated() {
                switch b {
                case UInt8(ascii: "{") where d == 0 && !indented:
                    parts.append(String(decoding: own.prefix(k), as: UTF8.self).trimmed)
                    break scan
                case UInt8(ascii: "{"), UInt8(ascii: "("), UInt8(ascii: "["): d += 1
                case UInt8(ascii: "}"), UInt8(ascii: ")"), UInt8(ascii: "]"): d -= 1
                default: break
                }
            }
            let end = code.utf8.lastIndex { $0 != 32 && $0 != 9 }.map { code.utf8.distance(from: code.utf8.startIndex, to: $0) + 1 } ?? 0
            parts.append(String(decoding: own.prefix(end), as: UTF8.self).trimmed)         // without a comment behind it
            if indented, d == 0 { break }
        }
        let s = parts.joined(separator: " ").replacingOccurrences(of: "( ", with: "(").trimmed
        return AgentFiles.line(s, 160)
    }

    private static func headings(_ lines: [String]) -> [Item] {
        var found: [(level: Int, line: Int, title: String)] = [], fence = (mark: Character(" "), count: 0)
        for (l, s) in lines.enumerated() {
            let t = s.trimmed, mark = t.first ?? " ", run = t.prefix { $0 == mark }.count, rest = t.dropFirst(run)
            if fence.count > 0 {                                               // a block ends with a bare fence that is no shorter
                if mark == fence.mark, run >= fence.count, rest.isEmpty { fence.count = 0 }
            } else if run >= 3, mark == "~" || mark == "`" && !rest.contains("`") {
                fence = (mark, run)
            } else if s.first == "#", run <= 6, rest.isEmpty || rest.first == " " || rest.first == "\t" {
                var title = String(rest).trimmed
                let closing = title.reversed().prefix { $0 == "#" }.count
                if closing > 0, title.count == closing || title.dropLast(closing).last?.isWhitespace == true { title = String(title.dropLast(closing)).trimmed }
                found.append((run, l + 1, title))
            }
        }
        return found.enumerated().map { k, h in
            let next = found[(k + 1)...].first { $0.level <= h.level }?.line ?? lines.count + 1
            return Item(kind: "section", names: [h.title], owner: "", depth: h.level - 1, lines: h.line...(next - 1), head: h.title)
        }
    }

    // MARK: Answers

    func rows(_ some: [Item]? = nil) -> [String] { (some ?? items).map { String(repeating: "  ", count: $0.depth) + "\($0.place) \($0.head)" } }

    /// The declarations with this name, and whether it is written like this; if none is, those with other capitals. "Shop.sell", "sell" and
    /// "sell()" are the same one.
    func named(_ symbol: String) -> (items: [Item], exact: Bool) {
        let s = language == .markdown ? symbol.trimmed : Self.plain(symbol)
        func hits(_ same: (String, String) -> Bool) -> [Item] {
            items.filter { i in i.names.contains { same($0, s) } || i.paths.contains { p in same(p, s) || same(String(p.suffix(s.count + 1)), "." + s) } }
        }
        var exact = hits(==)
        if exact.isEmpty, let dot = s.lastIndex(of: "."), case let type = s[..<dot], case let member = Rx("\\b" + NSRegularExpression.escapedPattern(for: String(s[s.index(after: dot)...])) + "\\b") {
            // What a type on one line holds has no row of its own.
            exact = items.filter { i in i.lines.count == 1 && Self.containers.contains(i.kind) && i.paths.contains { $0 == type || $0.hasSuffix("." + type) } && member.test(code[i.lines.lowerBound - 1]) }
        }
        return exact.isEmpty ? (hits { $0.caseInsensitiveCompare($1) == .orderedSame }, false) : (exact, true)
    }

    static func plain(_ symbol: String) -> String {
        let s = symbol.trimmed.replacingOccurrences(of: "`", with: "")
        guard let p = s.firstIndex(of: "("), p != s.startIndex else { return s }
        return String(s[..<p]).trimmed
    }

    /// The source of one declaration as numbered lines, together with the comment and the attributes above it.
    func source(_ i: Item) -> [String] {
        var from = i.lines.lowerBound - 1
        while language != .markdown, let k = above(from) { from = k }
        return (max(from + 1, i.lines.lowerBound - 60)...i.lines.upperBound).map { "\($0)\t\(AgentFiles.line(lines[$0 - 1], 400))" }
    }

    /// Where the comment or the attribute begins that ends right above line `l` (both counted from 0), nil if there is none.
    private func above(_ l: Int) -> Int? {
        var k = l - 1
        guard k >= 0, !lines[k].allSatisfy(\.isWhitespace) else { return nil }
        if blank(k) {
            while k > 0, inComment[k - 1] { k -= 1 }
            return blank(k) ? k : k + 1 < l ? k + 1 : nil
        }
        while k > 0, depth[k] > depth[l] { k -= 1 }
        return code[k].trimmed.hasPrefix("@") && !items.contains { $0.lines.upperBound == l } ? k : nil
    }
}

/// A source text with comments as spaces and strings as quotes, byte for byte, so that a bracket or a word in them counts for nothing.
private struct Blanked {
    private let t: [UInt8], language: Outline.Language
    private(set) var out: [UInt8], inString: [Bool], inComment: [Bool]
    private var i = 0
    /// For a quote or a slash: up to where none closes on this line, so that no line is read again for each of them.
    private var unclosed: [UInt8: Int] = [:]

    init(_ bytes: [UInt8], _ language: Outline.Language) {
        t = bytes
        out = bytes
        self.language = language
        inString = Array(repeating: false, count: bytes.reduce(1) { $1 == 10 ? $0 + 1 : $0 })
        inComment = inString
    }

    private func at(_ k: Int) -> UInt8 { k < t.count ? t[k] : 0 }
    private func has(_ s: StaticString, _ k: Int) -> Bool {
        k + s.utf8CodeUnitCount <= t.count && (0..<s.utf8CodeUnitCount).allSatisfy { t[k + $0] == s.utf8Start[$0] }
    }

    mutating func run() {
        var line = 0, last = -1                          // where the last byte of code is, to tell a division from a regular expression
        let hash = language == .python || language == .gdscript
        while i < t.count {
            let start = i, b = t[i]
            if hash ? b == UInt8(ascii: "#") : has("//", i) && !isAddress(i) {
                while i < t.count, t[i] != 10 { i += 1 }
                blank(start, i)
            } else if !hash, has("/*", i) {
                var open = 0
                repeat {
                    if has("/*", i), open == 0 || language == .swift { open += 1; i += 2 } else if has("*/", i) { open -= 1; i += 2 } else { i += 1 }
                } while open > 0 && i < t.count
                blank(start, min(i, t.count))
                for k in start..<min(i, t.count) where t[k] == 10 { inComment[line] = true; line += 1 }
            } else if let end = string(i, 0) ?? expression(i, last) {
                i = min(end, t.count)
                last = i - 1
                blank(start, i, UInt8(ascii: "\""))
                for k in start..<i where t[k] == 10 { if k < i - 1 { inString[line] = true }; line += 1 }
            } else {
                if b == 10 { line += 1 } else if b != 32, b != 9, b != 13 { last = i }
                i += 1
            }
        }
    }

    /// `https://x.y` in the text of a page.
    private func isAddress(_ i: Int) -> Bool { language == .js && i > 1 && t[i - 1] == UInt8(ascii: ":") && isalpha(Int32(t[i - 2])) != 0 && at(i + 2) > 32 }

    private mutating func blank(_ a: Int, _ b: Int, _ with: UInt8 = 32) { for k in a..<b where t[k] != 10 { out[k] = with } }

    /// Where the string that starts at `s` ends, nil if none does. A quote without a second one on its line is no string: it can be an apostrophe
    /// in the text of a page.
    private mutating func string(_ s: Int, _ nesting: Int) -> Int? {
        var k = s, hashes = 0
        if language == .swift, at(s) == UInt8(ascii: "#") {
            if s > 0, t[s - 1] == UInt8(ascii: "#") { return nil }               // seen at the first one
            while at(k) == UInt8(ascii: "#") { hashes += 1; k += 1 }
        }
        let quote = at(k), tick = quote == UInt8(ascii: "`")
        guard quote == UInt8(ascii: "\"") || language != .swift && quote == UInt8(ascii: "'") || language == .js && tick else { return nil }
        if k < (unclosed[quote] ?? 0) { return nil }
        var long = language != .js && at(k + 1) == quote && at(k + 2) == quote
        if long, language == .swift {                                         // three quotes begin a long string at the end of a line only: #"""# is one quote
            var e = k + 3
            while at(e) == 32 || at(e) == 9 || at(e) == 13 { e += 1 }
            long = e >= t.count || t[e] == 10
        }
        func closes(_ k: Int) -> Bool { at(k) == quote && (!long || at(k + 1) == quote && at(k + 2) == quote) && (0..<hashes).allSatisfy { at(k + (long ? 3 : 1) + $0) == UInt8(ascii: "#") } }
        k += long ? 3 : 1
        while k < t.count {
            if closes(k) { return k + (long ? 3 : 1) + hashes }
            if t[k] == 10, !long, !tick { break }
            let escape = t[k] == UInt8(ascii: "\\") && (0..<hashes).allSatisfy { at(k + 1 + $0) == UInt8(ascii: "#") }
            if nesting < 32, language == .swift, escape, at(k + 1 + hashes) == UInt8(ascii: "(") {
                k = inserted(k + 2 + hashes, UInt8(ascii: "("), UInt8(ascii: ")"), nesting + 1)
            } else if nesting < 32, tick, t[k] == UInt8(ascii: "$"), at(k + 1) == UInt8(ascii: "{") {
                k = inserted(k + 2, UInt8(ascii: "{"), UInt8(ascii: "}"), nesting + 1)
            } else {
                let next = at(k + 1 + hashes)
                if escape, language != .swift, next == 13, at(k + 2) == 10 { k += 1 }          // a backslash takes the line's end into the string
                k += escape && (next != 10 || language != .swift) ? 2 + hashes : 1
            }
        }
        if long || tick { return t.count }
        unclosed[quote] = k
        return nil
    }

    /// The end of the code in a string, `\(…)` or `${…}`, that starts at `s`.
    private mutating func inserted(_ s: Int, _ open: UInt8, _ close: UInt8, _ nesting: Int) -> Int {
        var k = s, d = 1
        while k < t.count {
            if let e = string(k, nesting) { k = max(e, k + 1); continue }
            if t[k] == open { d += 1 } else if t[k] == close { d -= 1; if d == 0 { return k + 1 } }
            k += 1
        }
        return k
    }

    private static let before: Set<String> = ["return", "typeof", "case", "in", "of", "do", "else", "void", "delete", "throw", "new", "yield", "await", "try"], heads: Set<String> = ["if", "while", "for", "with"]

    /// A regular expression: a slash where a value is due, up to the next one on its line. `last` is where the code before it ends.
    private mutating func expression(_ s: Int, _ last: Int) -> Int? {
        guard language == .js || language == .swift, t[s] == UInt8(ascii: "/"), s >= unclosed[t[s]] ?? 0, at(s + 1) != UInt8(ascii: ">") else { return nil }
        if language == .swift, [32, 9, 10, UInt8(ascii: ")")].contains(at(s + 1)) { return nil }          // the operator
        if last >= 0, !"(,=:[!&|?{;+-*%~^".utf8.contains(t[last]) {
            var w = last
            let head = t[last] == UInt8(ascii: ")")                             // `if (x) /a/.test(y)`, but `(a) / b`
            if head {
                var d = 0
                repeat { if out[w] == UInt8(ascii: ")") { d += 1 } else if out[w] == UInt8(ascii: "(") { d -= 1 }; w -= 1 } while d > 0 && w >= 0 && w > last - 2000
                while w >= 0, t[w] == 32 { w -= 1 }
            }
            let end = w
            while w >= 0, isalpha(Int32(t[w])) != 0 { w -= 1 }
            guard w < end, w < 0 || t[w] != UInt8(ascii: "."), (head ? Self.heads : Self.before).contains(String(decoding: t[(w + 1)...end], as: UTF8.self)) else { return nil }
        }
        var k = s + 1, set = false
        while k < t.count, t[k] != 10 {
            switch t[k] {
            case UInt8(ascii: "\\"): if at(k + 1) != 10 { k += 1 }
            case UInt8(ascii: "["): set = true
            case UInt8(ascii: "]"): set = false
            case UInt8(ascii: "/") where !set: return k + 1
            default: break
            }
            k += 1
        }
        unclosed[t[s]] = k
        return nil
    }
}

extension AgentFiles {
    static let maxRows = 250, maxSource = 150, maxPlaces = 8

    /// Where things are: a file's declarations with their lines, a folder's files with their types, or with `symbol` the source of that one.
    @_spi(Internal) public static func outline(_ root: String, _ rel: String = ".", symbol: String = "") throws -> String {
        let full = Files.join(root, rel), symbol = symbol.trimmed
        if Files.isDir(full) { return try folder(root, rel, symbol) }
        guard let language = Outline.language(rel) else {
            _ = try text(full, rel)
            return "FAIL: \(rel): no outline for this kind of file; use file_search and file_read"
        }
        let o = Outline(try text(full, rel), language)
        if symbol.isEmpty {
            let what = language == .markdown ? "heading" : "declaration"
            return "OK: \(rel): \(o.items.count) \(what)\(o.items.count == 1 ? "" : "s") in \(o.lines.count) lines" + few(o.rows())
        }
        let hits = o.named(symbol).items
        guard hits.isEmpty else { return "OK: " + (hits.count > 1 ? "\(hits.count) declarations\n" : "") + shown(hits.map { (rel, o, $0) }) }
        return missing(symbol, rel, o.items)
    }

    private static func few(_ rows: [String]) -> String {
        rows.prefix(maxRows).map { "\n" + $0 }.joined() + (rows.count > maxRows ? "\n... \(rows.count - maxRows) more; name one with symbol" : "")
    }

    /// What there is instead: what the type holds, for `Shop.buy`, else names like this one.
    private static func missing(_ symbol: String, _ rel: String, _ items: [Outline.Item]) -> String {
        let parts = Outline.plain(symbol).components(separatedBy: "."), s = parts.last ?? symbol
        var near: [String] = []
        if parts.count > 1, case let type = parts.dropLast().joined(separator: "."), case let own = items.filter({ $0.owner == type || $0.owner.hasSuffix("." + type) }), !own.isEmpty {
            return "FAIL: \(type) has no \(s) in \(rel); it has " + own.flatMap(\.names).prefix(60).joined(separator: ", ")
        }
        for p in items.flatMap(\.paths) where near.count < 10 && p.range(of: s, options: .caseInsensitive) != nil && !near.contains(p) { near.append(p) }
        return "FAIL: nothing is called \(symbol) in \(rel)" + (near.isEmpty || s.isEmpty ? "" : "; similar: " + near.joined(separator: ", "))
    }

    /// Each declaration under its place. Many are named only, and so is what a long type holds.
    private static func shown(_ hits: [(rel: String, o: Outline, i: Outline.Item)]) -> String {
        if hits.count > maxPlaces {
            return hits.prefix(maxRows).map { "\($0.rel):\($0.i.place) \($0.i.head)" }.joined(separator: "\n") + "\nname one as Type.member, or give its file as path, to read it"
        }
        return hits.map { rel, o, i in
            let place = "\(rel):\(i.place) \(i.head)"
            let inside = o.items.filter { $0.depth > i.depth && i.lines.contains($0.lines.lowerBound) && i.lines != $0.lines }
            if i.lines.count > maxSource, !inside.isEmpty {
                return place + ": \(i.lines.count) lines, so its outline; name a member or read the lines you need" + few(o.rows(inside))
            }
            let s = o.source(i)
            return place + "\n" + s.prefix(maxRead).joined(separator: "\n") + (s.count > maxRead ? "\n... \(s.count - maxRead) more lines" : "")
        }.joined(separator: "\n")
    }

    /// The code under a folder. Markdown is outlined only by name: a folder's headings say nothing about its code.
    private static func folder(_ root: String, _ rel: String, _ symbol: String) throws -> String {
        let (all, fail) = files(root, rel)
        if let fail { return fail }
        let code = all.filter { ![nil, .markdown].contains(Outline.language($0)) }.sorted(), parts = Outline.plain(symbol).components(separatedBy: ".")
        var hits: [(rel: String, o: Outline, i: Outline.Item)] = [], like = hits, rows: [String] = [], near: [Outline.Item] = [], unread: [String] = []
        let home = Files.resolve(root) + "/"
        for f in code {
            let real = Files.resolve(Files.join(root, f))
            guard real.hasPrefix(home), !Workspace.isGit(String(real.dropFirst(home.count))) else { continue }        // a link can lead anywhere
            guard let t = try? text(real, f) else { unread.append(f); continue }
            guard symbol.isEmpty || parts.contains(where: { t.range(of: $0, options: .caseInsensitive) != nil }), let l = Outline.language(f) else { continue }
            let o = Outline(t, l)
            if !symbol.isEmpty {
                let found = o.named(symbol)
                if found.exact { hits += found.items.map { (f, o, $0) } } else { like += found.items.map { (f, o, $0) } }
                near += o.items
                continue
            }
            let top = o.items.filter { $0.depth == 0 }.map { "\($0.kind) \($0.names[0])" }
            if !top.isEmpty { rows.append(line("\(f) (\(o.lines.count) lines): " + top.joined(separator: ", "), 240)) }
        }
        let note = unread.isEmpty ? "" : "\nnot read (too large or not UTF-8): " + unread.prefix(10).joined(separator: ", ") + (unread.count > 10 ? " and \(unread.count - 10) more" : "")
        if symbol.isEmpty {
            return "OK: \(rows.count) file\(rows.count == 1 ? "" : "s") with declarations" + (rows.count > maxRows ? "; the first \(maxRows), narrow with path" : "")
                + rows.prefix(maxRows).map { "\n" + $0 }.joined() + note
        }
        if hits.isEmpty { hits = like }                                       // "Size" is the type, not every size
        guard !hits.isEmpty else { return missing(symbol, rel == "." ? "this folder" : rel, near) + note }
        return "OK: \(hits.count) declaration\(hits.count == 1 ? "" : "s")\n" + shown(hits) + note
    }
}
#endif
