// Where things are in a source file: its declarations and the lines each one takes, read from the text without a compiler.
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
    private var inString: [Bool] = []            // whether the end of the line lies in a string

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
        code = Self.split(blank.out)
        depth = [0]
        inString = blank.inString
        var d = 0
        for b in blank.out {
            switch b {
            case UInt8(ascii: "{"), UInt8(ascii: "("), UInt8(ascii: "["): d += 1
            case UInt8(ascii: "}"), UInt8(ascii: ")"), UInt8(ascii: "]"): d -= 1
            case 10: depth.append(d)
            default: break
            }
        }
        depth.append(d)
        find()
    }

    private static func split(_ bytes: [UInt8]) -> [String] {
        var all = bytes.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self) }
        if all.last == "" { all.removeLast() }
        return all
    }

    // MARK: Declarations

    private static let name = #"\s+\(?`?([^\s\w(`]+|[^\s(:<{=,;?!`]+)"#
    private static let swift = Rx(#"^\s*(?:(?:@[\w.]+(?:\([^)]*\))?|(?:public|private|fileprivate|internal|open|package|static|final|override|mutating|nonmutating|nonisolated|isolated|lazy|weak|unowned|indirect|convenience|required|dynamic|infix|prefix|postfix|consuming|borrowing|distributed|class(?=\s+(?:func|var|let|subscript|override|final|private|public)\b))(?:\((?:set|unsafe|safe)\))?)\s+)*(?:(init|deinit|subscript)\b|(actor|class|struct|enum|extension|protocol|func|var|let|typealias|associatedtype|macro|precedencegroup|operator)\#(name))"#)
    private static let js = Rx(#"^\s*(?:(?:export|default|declare|abstract|async)\s+)*(class|interface|enum|namespace|type|function|const|let|var)\b\s*\*?\s*([\w$]+)"#)
    private static let method = Rx(#"^\s*(?:(?:public|private|protected|static|readonly|override|abstract|async|get|set)\s+)*\*?\s*(#?[\w$]+)\s*(?:<[^>]*>)?\("#)
    private static let python = Rx(#"^\s*(?:async\s+)?(class|def)\s+(\w+)"#), pythonValue = Rx(#"^(\w+)\s*(?::[^=]*)?=(?!=)"#)
    private static let gdscript = Rx(#"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:static\s+)?(class_name|class|func|signal|enum|var|const)\s+(\w+)"#)
    private static let containers: Set<String> = ["actor", "class", "struct", "enum", "extension", "protocol", "namespace"]
    private static let values: Set<String> = ["var", "let", "const"]
    private static let more = Rx(#",\s*`?(\w+)`?\s*[:=](?!=)"#)
    private static let noise = Rx(#"^(?:(?:@[\w.]+(?:\([^)]*\))?|public|internal|open|package|final|export|default|declare)\s+)+"#)

    private var indented: Bool { language == .python || language == .gdscript }

    private func declaration(_ l: Int, in kind: String) -> (kind: String, name: String)? {
        let s = code[l]
        switch language {
        case .swift: return Self.swift.first(s).map { $0[1].isEmpty ? ($0[2], $0[3]) : ($0[1], $0[1]) }
        case .js:
            if let m = Self.js.first(s) { return (m[1], m[2]) }
            return kind == "class" ? Self.method.first(s).map { ("function", $0[1]) } : nil
        case .python: return Self.python.first(s).map { ($0[1], $0[2]) } ?? (kind.isEmpty ? Self.pythonValue.first(s).map { ("var", $0[1]) } : nil)
        case .gdscript: return Self.gdscript.first(s).map { ($0[1], $0[2]) }
        case .markdown: return nil
        }
    }

    private mutating func find() {
        var open: [(item: Item, depth: Int)] = [], l = 0        // the types around line l
        while l < code.count {
            while let t = open.last, t.item.lines.upperBound < l + 1 { open.removeLast() }
            let around = open.last
            guard !blank(l), l == 0 || !inString[l - 1], depth[l] == (indented ? 0 : around.map { $0.depth + 1 } ?? 0),
                  let d = declaration(l, in: around?.item.kind ?? "") else { l += 1; continue }
            let end = indented ? endByIndent(l) : endByBrackets(l), value = Self.values.contains(d.kind)
            let names = [d.name] + (value && !indented ? alsoNamed(l...end) : [])
            let item = Item(kind: d.kind, names: names, owner: around?.item.paths.first ?? "", depth: open.count, lines: l + 1...end + 1, head: head(l...end, value: value))
            items.append(item)
            if Self.containers.contains(d.kind), open.count < Self.maxNesting { open.append((item, depth[l])); l += 1 } else { l = end + 1 }
        }
    }

    private func blank(_ l: Int) -> Bool { code[l].allSatisfy(\.isWhitespace) }

    /// The first line after which every bracket is closed again and nothing goes on: neither this line nor the next one says so.
    private func endByBrackets(_ start: Int) -> Int {
        var tail = ""
        for l in start..<code.count {
            if !blank(l) { tail = code[l].trimmed }
            if inString[l] || depth[l + 1] > depth[start] { continue }
            if depth[l + 1] < depth[start] { return l }
            if ["=", ",", "->", "+", "&&", "||", ":", "=>"].contains(where: tail.hasSuffix) { continue }
            let next = code[(l + 1)...].prefix(8).first { !$0.allSatisfy(\.isWhitespace) }?.trimmed ?? ""
            if ["{", ".", ",", "->", "=", "?", ":", "+", "&&", "||", "where ", "throws", "async ", "rethrows"].contains(where: next.hasPrefix) { continue }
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

    /// `b` in `let a = 1, b = 2`.
    private func alsoNamed(_ r: ClosedRange<Int>) -> [String] {
        var d = 0, flat = ""
        for c in code[r].joined(separator: " ").unicodeScalars {
            if "{([".unicodeScalars.contains(c) { d += 1 } else if "})]".unicodeScalars.contains(c) { d -= 1 } else if d == 0 { flat.unicodeScalars.append(c) }
        }
        return Self.more.all(flat).map { $0[1] }
    }

    /// The declaration as it is written, without its body, on one line. Of a value only the first line.
    private func head(_ r: ClosedRange<Int>, value: Bool) -> String {
        var parts: [String] = [], d = 0
        scan: for l in r.prefix(value ? 1 : 20) {
            let own = Array(lines[l].utf8)
            for (k, b) in code[l].utf8.enumerated() {
                switch b {
                case UInt8(ascii: "{") where d == 0 && !indented:
                    parts.append(String(decoding: own.prefix(k), as: UTF8.self).trimmed)
                    break scan
                case UInt8(ascii: "{"), UInt8(ascii: "("), UInt8(ascii: "["): d += 1
                case UInt8(ascii: "}"), UInt8(ascii: ")"), UInt8(ascii: "]"): d -= 1
                default: break
                }
            }
            let end = code[l].utf8.lastIndex { $0 != 32 && $0 != 9 }.map { code[l].utf8.distance(from: code[l].utf8.startIndex, to: $0) + 1 } ?? 0
            parts.append(String(decoding: own.prefix(end), as: UTF8.self).trimmed)         // without a comment behind it
            if indented, d == 0 { break }
        }
        let s = parts.joined(separator: " ").replacingOccurrences(of: "( ", with: "(").trimmed
        return AgentFiles.line(indented ? s : Self.noise.sub(s, ""), 160)
    }

    private static let heading = Rx(#"^(#{1,6})\s+(.*?)\s*#*$"#)
    private static func headings(_ lines: [String]) -> [Item] {
        var found: [(level: Int, line: Int, title: String)] = [], fence = ""
        for (l, s) in lines.enumerated() {
            let t = s.trimmed
            if let f = ["```", "~~~"].first(where: t.hasPrefix) { fence = fence.isEmpty ? f : fence == f ? "" : fence; continue }
            if fence.isEmpty, let m = heading.first(s) { found.append((m[1].count, l + 1, m[2])) }
        }
        return found.enumerated().map { k, h in
            let next = found[(k + 1)...].first { $0.level <= h.level }?.line ?? lines.count + 1
            return Item(kind: "section", names: [h.title], owner: "", depth: h.level - 1, lines: h.line...(next - 1), head: h.title)
        }
    }

    // MARK: Answers

    func rows(_ some: [Item]? = nil) -> [String] { (some ?? items).map { String(repeating: "  ", count: $0.depth) + "\($0.place) \($0.head)" } }

    /// The declarations with this name: as written, else in any case. "Shop.sell", "sell" and "sell()" are the same one.
    func named(_ symbol: String) -> [Item] {
        let s = language == .markdown ? symbol.trimmed : Self.plain(symbol)
        func hits(_ same: (String, String) -> Bool) -> [Item] {
            items.filter { i in i.names.contains { same($0, s) } || i.paths.contains { p in same(p, s) || same(String(p.suffix(s.count + 1)), "." + s) } }
        }
        let exact = hits(==)
        return exact.isEmpty ? hits { $0.caseInsensitiveCompare($1) == .orderedSame } : exact
    }

    static func plain(_ symbol: String) -> String {
        let s = symbol.trimmed.replacingOccurrences(of: "`", with: "")
        guard let p = s.firstIndex(of: "("), p != s.startIndex else { return s }
        return String(s[..<p]).trimmed
    }

    /// The source of one declaration as numbered lines, together with the comment and the attributes above it.
    func source(_ i: Item) -> [String] {
        var from = i.lines.lowerBound
        let marks = language == .markdown ? [] : indented ? ["#", "@"] : ["//", "/*", "*", "@"]
        while from > 1, case let above = lines[from - 2].trimmed, marks.contains(where: above.hasPrefix) { from -= 1 }
        return (from...i.lines.upperBound).map { "\($0)\t\(AgentFiles.line(lines[$0 - 1], 400))" }
    }
}

/// A source text with comments as spaces and strings as quotes, byte for byte, so that a bracket or a word in them counts for nothing.
private struct Blanked {
    private let t: [UInt8], language: Outline.Language
    private(set) var out: [UInt8], inString: [Bool]
    private var i = 0

    init(_ bytes: [UInt8], _ language: Outline.Language) {
        t = bytes
        out = bytes
        self.language = language
        inString = Array(repeating: false, count: bytes.reduce(1) { $1 == 10 ? $0 + 1 : $0 })
    }

    private func at(_ k: Int) -> UInt8 { k < t.count ? t[k] : 0 }
    private func has(_ s: StaticString, _ k: Int) -> Bool {
        k + s.utf8CodeUnitCount <= t.count && (0..<s.utf8CodeUnitCount).allSatisfy { t[k + $0] == s.utf8Start[$0] }
    }

    mutating func run() {
        var line = 0, last: UInt8 = 0                    // the last byte of code, to tell a division from a regular expression
        let hash = language == .python || language == .gdscript
        while i < t.count {
            let start = i, b = t[i]
            if hash ? b == UInt8(ascii: "#") : has("//", i) {
                while i < t.count, t[i] != 10 { i += 1 }
                blank(start, i)
            } else if !hash, has("/*", i) {
                var open = 0
                repeat {
                    if has("/*", i), open == 0 || language == .swift { open += 1; i += 2 } else if has("*/", i) { open -= 1; i += 2 } else { i += 1 }
                } while open > 0 && i < t.count
                blank(start, min(i, t.count))
                for k in start..<min(i, t.count) where t[k] == 10 { line += 1 }
            } else if let end = string(i, 0) ?? (language == .js ? expression(i, last) : nil) {
                i = min(end, t.count)
                last = UInt8(ascii: "\"")
                blank(start, i, last)
                for k in start..<i where t[k] == 10 { if k < i - 1 { inString[line] = true }; line += 1 }
            } else {
                if b == 10 { line += 1 } else if b != 32, b != 9 { last = b }
                i += 1
            }
        }
    }

    private mutating func blank(_ a: Int, _ b: Int, _ with: UInt8 = 32) { for k in a..<b where t[k] != 10 { out[k] = with } }

    /// Where the string that starts at `s` ends, nil if none does. One that is not closed ends with its line.
    private func string(_ s: Int, _ nesting: Int) -> Int? {
        var k = s, hashes = 0
        if language == .swift { while at(k) == UInt8(ascii: "#") { hashes += 1; k += 1 } }
        let quote = at(k), tick = quote == UInt8(ascii: "`")
        guard quote == UInt8(ascii: "\"") || language != .swift && quote == UInt8(ascii: "'") || language == .js && tick else { return nil }
        let long = language != .js && at(k + 1) == quote && at(k + 2) == quote
        func closes(_ k: Int) -> Bool { at(k) == quote && (!long || at(k + 1) == quote && at(k + 2) == quote) && (0..<hashes).allSatisfy { at(k + (long ? 3 : 1) + $0) == UInt8(ascii: "#") } }
        k += long ? 3 : 1
        while k < t.count {
            if closes(k) { return k + (long ? 3 : 1) + hashes }
            if t[k] == 10, !long, !tick { return k }
            let escape = t[k] == UInt8(ascii: "\\") && (0..<hashes).allSatisfy { at(k + 1 + $0) == UInt8(ascii: "#") }
            if nesting < 32, language == .swift, escape, at(k + 1 + hashes) == UInt8(ascii: "(") {
                k = inserted(k + 2 + hashes, UInt8(ascii: "("), UInt8(ascii: ")"), nesting + 1)
            } else if nesting < 32, tick, t[k] == UInt8(ascii: "$"), at(k + 1) == UInt8(ascii: "{") {
                k = inserted(k + 2, UInt8(ascii: "{"), UInt8(ascii: "}"), nesting + 1)
            } else {
                k += escape ? 2 + hashes : 1
            }
        }
        return t.count
    }

    /// The end of the code in a string, `\(…)` or `${…}`, that starts at `s`.
    private func inserted(_ s: Int, _ open: UInt8, _ close: UInt8, _ nesting: Int) -> Int {
        var k = s, d = 1
        while k < t.count {
            if let e = string(k, nesting) { k = max(e, k + 1); continue }
            if t[k] == open { d += 1 } else if t[k] == close { d -= 1; if d == 0 { return k + 1 } }
            k += 1
        }
        return k
    }

    /// A JavaScript regular expression: a slash where no value came before, up to the next one on the line.
    private func expression(_ s: Int, _ last: UInt8) -> Int? {
        guard t[s] == UInt8(ascii: "/"), last == 0 || "(,=:[!&|?{};+-*%<>~^".utf8.contains(last) else { return nil }
        var k = s + 1, set = false
        while k < t.count, t[k] != 10 {
            switch t[k] {
            case UInt8(ascii: "\\"): k += 1
            case UInt8(ascii: "["): set = true
            case UInt8(ascii: "]"): set = false
            case UInt8(ascii: "/") where !set: return k + 1
            default: break
            }
            k += 1
        }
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
        let hits = o.named(symbol)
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
        let code = all.filter { ![nil, .markdown].contains(Outline.language($0)) }.sorted(), parts = Outline.plain(symbol).components(separatedBy: "."), word = parts.last ?? ""
        var hits: [(String, Outline, Outline.Item)] = [], rows: [String] = [], near: [Outline.Item] = []
        for f in code {
            guard let t = try? text(Files.join(root, f), f), symbol.isEmpty || parts.contains(where: { t.range(of: $0, options: .caseInsensitive) != nil }), let l = Outline.language(f) else { continue }
            let o = Outline(t, l)
            if !symbol.isEmpty { hits += o.named(symbol).map { (f, o, $0) }; near += o.items; continue }
            let top = o.items.filter { $0.depth == 0 }.map { "\($0.kind) \($0.names[0])" }
            if !top.isEmpty { rows.append(line("\(f) (\(o.lines.count) lines): " + top.joined(separator: ", "), 240)) }
        }
        if symbol.isEmpty {
            return "OK: \(rows.count) files with declarations" + (rows.count > maxRows ? "; the first \(maxRows), narrow with path" : "") + rows.prefix(maxRows).map { "\n" + $0 }.joined()
        }
        let exact = hits.filter { h in h.2.names.contains(word) }
        if !exact.isEmpty { hits = exact }                          // "Size" is the type, not every size
        guard !hits.isEmpty else { return missing(symbol, rel == "." ? "this folder" : rel, near) }
        return "OK: \(hits.count) declaration\(hits.count == 1 ? "" : "s")\n" + shown(hits)
    }
}
