// Turning sources into indexable text: markdown-aware passage chunking, readable text from HTML pages and Apple DocC JSON, and a
// web loader limited to approved domains.
import Foundation
@_spi(Internal) import SwilChainCore

/// Splits one source into passages suitable for indexing.
public protocol TextChunker: Sendable {
    /// Passages of `text`, each prefixed with `[title › heading]`.
    func chunks(_ text: String, title: String) -> [String]
}

/// Splits on blank lines and packs paragraphs up to `maxChars`, starting a new passage at a heading once the current one has 200 characters.
public struct MarkdownChunker: TextChunker {
    static let heading = Rx("^\\s*#{1,6}\\s+(.*)"), blank = Rx("\\n\\s*\\n")
    /// Target maximum passage length in characters.
    public var maxChars: Int

    /// Configures the passage size budget.
    public init(maxChars: Int = 1100) { self.maxChars = maxChars }

    public func chunks(_ text: String, title: String) -> [String] {
        var out: [String] = [], cur: [String] = [], heading = ""
        func flush() { out.append("[\(title)\(heading.isEmpty ? "" : " › " + heading)]\n" + cur.joined(separator: "\n\n")) }
        for block in Self.blank.split(text) {
            let m = Self.heading.first(block)
            let len = cur.joined(separator: "\n\n").count
            if !cur.isEmpty, len + block.count > maxChars || (m != nil && len > 200) {
                flush()
                cur = []
            }
            if let m = m { heading = m[1].trimmed.cut(80) }
            if !block.trimmed.isEmpty { cur.append(block.trimmed) }
        }
        if !cur.isEmpty { flush() }
        return out
    }
}

/// Extracts indexable text from HTML pages and DocC JSON.
public enum TextExtract: Sendable {
    /// Readable text and title of an HTML page (scripts, navigation and forms dropped; headings kept as markdown).
    public static func html(_ html: String) -> (title: String, text: String) {
        let skipTags: Set<String> = ["script", "style", "nav", "footer", "header", "noscript", "svg", "form"]
        let blockTags: Set<String> = ["p", "li", "div", "tr", "br", "section"]
        var out = "", title = "", skip = 0, inTitle = false, comments = true
        var raw = ""                                                  // the script or style that is open: only its own end is a tag in it
        var i = html.startIndex
        let lastEnd = html.lastIndex(of: ">") ?? i                    // no tag ends after it: do not search for one from every `<`
        func unescape(_ s: String) -> String {
            s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
        }
        while i < html.endIndex {
            if comments, raw.isEmpty, html[i...].hasPrefix("<!--") {
                var end = html[i...].firstIndex(of: ">")
                while let e = end, !html[..<e].hasSuffix("--") { end = html[html.index(after: e)...].firstIndex(of: ">") }
                if let end { i = html.index(after: end); continue }
                comments = false                                      // no comment ends after it: do not search from every one
            }
            let markup = html[i] == "<" && i < lastEnd && (raw.isEmpty || html[i...].prefix(raw.count + 2).lowercased() == "</" + raw)
            if markup, let close = html[i...].firstIndex(of: ">") {
                let inner = html[html.index(after: i)..<close]
                let end = inner.hasPrefix("/")
                let tag = String(inner.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }).lowercased()
                if end {
                    if tag == raw { raw = "" }
                    if skipTags.contains(tag), skip > 0 { skip -= 1 } else if tag == "title" { inTitle = false }
                } else if skipTags.contains(tag) {
                    if !inner.hasSuffix("/") { skip += 1; raw = ["script", "style"].contains(tag) ? tag : "" }
                }
                else if tag == "title" { inTitle = true }
                else if ["h1", "h2", "h3"].contains(tag) { out += "\n\n" + String(repeating: "#", count: Int(tag.dropFirst()) ?? 1) + " " }
                else if blockTags.contains(tag) { out += "\n\n" }
                i = html.index(after: close)
            } else {
                let next = html[html.index(after: i)...].firstIndex(of: "<") ?? html.endIndex
                let data = unescape(String(html[i..<next]))
                if inTitle { title += data } else if skip == 0 { out += data }
                i = next
            }
        }
        return (title, out)
    }

    /// Text of Apple's DocC JSON (the documentation pages are rendered client-side; the JSON holds the content).
    public static func docc(_ node: JSON, _ out: inout String) {
        if case .object(let o) = node {
            if node["type"].s == "heading", node["text"].truthy { out += "\n\n## " + node["text"].s + "\n\n" }
            else if let t = node["text"].str { out += t }
            else if let c = node["code"].str { out += c }
            for k in o.keys.sorted() where ["inlineContent", "content", "primaryContentSections", "abstract", "items", "title", "declarations", "tokens"].contains(k) {
                if k == "title", let t = o[k]!.str { out += "\n\n# " + t + "\n\n" } else { docc(o[k]!, &out) }
            }
            if ["paragraph", "listItem"].contains(node["type"].s) { out += "\n\n" }
        } else if case .array(let a) = node {
            for v in a { docc(v, &out) }
        }
    }
}

/// Fetches a page from an approved domain (or a subdomain of one) as plain text. developer.apple.com documentation URLs are read
/// from their DocC JSON.
public struct WebDocumentLoader: Sendable {
    /// Outcome of applying domain policy and extracting a remote document.
    public enum Page: Equatable, Sendable {
        /// The extracted title and searchable body.
        case document(title: String, text: String)
        /// The loader rejected this source for the given reason.
        case excluded(String)
    }

    let approvedDomains: @Sendable () -> [String]
    let fetch: @Sendable (String) throws -> Data

    /// Checks domains at load time and optionally uses a custom fetch operation.
    ///
    /// The built-in downloader sends `userAgent` as the `User-Agent` header (default `swilchain-rag/0.1`), follows a redirect only
    /// to an approved domain, and reads at most 2 MB within 30 seconds. A custom `fetch` replaces that downloader, so it sends its
    /// own headers, decides about redirects itself, and `userAgent` is not used.
    public init(approvedDomains: @escaping @Sendable () -> [String], userAgent: String = "swilchain-rag/0.1",
                fetch: (@Sendable (String) throws -> Data)? = nil) {
        self.approvedDomains = approvedDomains
        self.fetch = fetch ?? { url in
            let (status, data) = try Http.page(url, headers: ["User-Agent": userAgent], timeout: 30, limit: Self.maxPage) {
                try Self.check($0, approvedDomains())
            }
            guard (200..<300).contains(status) else { throw SwilError.transport("HTTP \(status) from \(URL(string: url)?.host ?? "")") }
            return data
        }
    }

    private static let maxPage = 2_000_000
    private struct Excluded: Error { let reason: String }
    private static func check(_ url: URL?, _ approved: [String]) throws {
        let host = url?.host ?? ""
        guard approved.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { throw Excluded(reason: "\(host) is not an approved domain") }
        guard ["http", "https"].contains(url?.scheme?.lowercased()) else { throw Excluded(reason: "only http(s) URLs can be fetched") }
    }

    /// The page's title (the URL when it has none) and normalised text, or why it was skipped.
    public func load(_ url: String) throws -> Page {
        do { return try document(url) } catch let excluded as Excluded { return .excluded(excluded.reason) }
    }

    private func document(_ url: String) throws -> Page {
        try Self.check(URL(string: url), approvedDomains())
        var target = url
        if let m = Rx("^https://developer\\.apple\\.com/documentation/([^?#]+?)/?(?:[?#].*)?$").first(url) {
            target = "https://developer.apple.com/tutorials/data/documentation/\(m[1]).json"
        }
        let raw = String(decoding: try fetch(target).prefix(Self.maxPage), as: UTF8.self)
        var title = url, text = ""
        if target.hasSuffix(".json") {
            guard let doc = JSON.parse(raw) else { return .excluded("page has no readable text") }
            title = doc["metadata"]["title"].str ?? url
            TextExtract.docc(["title": J(title), "abstract": doc["abstract"], "primaryContentSections": doc["primaryContentSections"]], &text)
        } else {
            let t = TextExtract.html(raw)
            title = firstNonEmpty(t.title.trimmed, url)
            text = t.text
        }
        text = Rx("[ \\t]+").sub(Rx("\\n\\s*\\n\\s*").sub(text, "\n\n"), " ").trimmed
        return text.count < 200 ? .excluded("page has no readable text") : .document(title: title, text: text)
    }
}
