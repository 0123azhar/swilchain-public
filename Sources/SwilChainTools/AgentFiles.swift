// File reading, searching and editing for agents inside one folder (Workspace), and the file_* tools over them.
#if os(macOS)  // git, grep, a terminal and the sandbox are programs, and iOS lets no app start one
@_spi(Internal) import SwilChainCore
import Foundation

/// File reading, searching and editing for agents. Callers pass paths already resolved and scope-checked (Workspace.path).
public enum AgentFiles: Sendable {
    @_spi(Internal) public static let maxRead = 400, maxBytes = 2_000_000

    @_spi(Internal) public static func text(_ full: String, _ rel: String) throws -> String {
        if Files.isDir(full) { throw SwilError.value("\(rel) is a folder; use file_list") }
        guard Files.exists(full) else { throw SwilError.value("\(rel) does not exist") }
        if Files.size(full) > maxBytes { throw SwilError.value("\(rel) is larger than \(maxBytes / 1_000_000) MB; search it with file_search") }
        guard let d = FileManager.default.contents(atPath: full), let s = String(data: d, encoding: .utf8) else {
            throw SwilError.value("\(rel) is not UTF-8 text")
        }
        return s
    }

    /// Numbered lines `offset...` (1-based), at most `limit`.
    @_spi(Internal) public static func read(_ full: String, _ rel: String, offset: Int = 1, limit: Int = 150) throws -> String {
        var all = try text(full, rel).components(separatedBy: "\n")
        if all.last == "" { all.removeLast() }
        // offset is clamped: from + n - 1 overflowed (a trap) for offsets near Int.max
        let from = max(1, min(offset, all.count + 1)), n = max(1, min(limit, maxRead)), to = min(all.count, from + n - 1)
        if all.isEmpty { return "OK: \(rel) is empty" }
        guard from <= all.count else { return "FAIL: \(rel) has \(all.count) lines" }
        let body = (from...to).map { "\($0)\t\(line(all[$0 - 1], 400))" }.joined(separator: "\n")
        return "OK: \(rel) lines \(from)-\(to) of \(all.count)" + (to < all.count ? " (offset=\(to + 1) for more)" : "") + "\n" + body
    }

    /// At most `n` characters of a line. A longer one says how much is missing: a model must not take a part for the whole.
    static func line(_ s: String, _ n: Int) -> String { s.count <= n ? s : "\(s.cut(n)) … cut, \(s.count - n) more characters" }

    @_spi(Internal) public static func write(_ full: String, _ rel: String, _ content: String) throws -> String {
        if Files.isDir(full) { throw SwilError.value("\(rel) is a folder") }
        let existed = Files.exists(full)
        try Files.mkdir((full as NSString).deletingLastPathComponent)
        try Files.write(full, content)
        return "OK: \(existed ? "replaced" : "created") \(rel) (\(content.lines.count) lines)"
    }

    /// Replace exact text. Each `old` must occur once unless `all`. Edits apply in order and the file is written only when all
    /// of them fit; the reply names the changed lines so no re-read is needed.
    @_spi(Internal) public static func edit(_ full: String, _ rel: String, _ edits: [(old: String, new: String, all: Bool)]) throws -> String {
        var s = try text(full, rel), places: [String] = []
        for (k, e) in edits.enumerated() {
            let which = edits.count > 1 ? "edit \(k + 1): " : ""
            if e.old.isEmpty { throw SwilError.value(which + "old must not be empty; use file_write to create a file") }
            if e.old == e.new { throw SwilError.value(which + "old and new are the same") }
            let n = s.components(separatedBy: e.old).count - 1
            if n == 0 { throw SwilError.value(which + "old text not found in \(rel); it must match exactly, including whitespace (file_read the lines first)") }
            if n > 1, !e.all { throw SwilError.value(which + "old text occurs \(n) times in \(rel); add surrounding lines to make it unique, or pass all=true") }
            let r = s.range(of: e.old)!
            let line = s[..<r.lowerBound].utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }, added = e.new.components(separatedBy: "\n").count   // bytes: "\r\n" is one Character and would not count
            s = e.all ? s.replacingOccurrences(of: e.old, with: e.new) : s.replacingCharacters(in: r, with: e.new)
            places.append("line \(line)" + (added > 1 ? "-\(line + added - 1)" : "") + (n > 1 ? " (\(n) places)" : ""))
        }
        try Files.write(full, s)
        return "OK: edited \(rel) at " + places.joined(separator: ", ")
    }

    @_spi(Internal) public static func edit(_ full: String, _ rel: String, old: String, new: String, all: Bool = false) throws -> String {
        try edit(full, rel, [(old, new, all)])
    }

    /// Whether git can tell which files under `root` to leave out: the folder is a repository, or it lies in one that would not ignore a
    /// new file in it, and holds no other repository, whose files git would not name.
    @_spi(Internal) public static func isRepo(_ root: String) -> Bool {
        var dir = root
        while !Files.exists(Files.join(dir, ".git")) {
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent.isEmpty { return false }
            dir = parent
        }
        func git(_ args: String...) -> ShResult { Sh.run(["git", "-C", root] + args, timeout: 10) }
        if dir == root { return true }
        guard git("check-ignore", "-q", "--no-index", "a new file").code == 1 else { return false }
        let new = git("ls-files", "-o", "--exclude-standard", "-z"), known = git("ls-files", "-s", "-z")
        return new.ok && known.ok && !new.out.components(separatedBy: "\0").contains { $0.hasSuffix("/") }        // "name/" is a repository
            && !known.out.components(separatedBy: "\0").contains { $0.hasPrefix("160000 ") }                      // and so is this, a submodule
    }

    /// Whether a file under `rel` fits `glob`: by its name or, for a glob with folders, by its path from the root or from `rel`.
    static func fits(_ glob: String, under rel: String) -> (String) -> Bool {
        let rx = Glob.rx(glob)
        if !glob.contains("/") { return { rx.test(($0 as NSString).lastPathComponent) } }
        return { rx.test($0) || rel != "." && rx.test(String($0.dropFirst(rel.count + 1))) }
    }

    /// Files under `rel`, git-ignored ones left out, or why they cannot be listed.
    static func files(_ root: String, _ rel: String) -> (files: [String], fail: String?) {
        let base = Files.join(root, rel)
        guard Files.exists(base) else { return ([], "FAIL: \(rel) does not exist") }
        var files: [String]
        if isRepo(root) {
            let r = Sh.run(["git", "-C", root, "ls-files", "-co", "--exclude-standard", "-z", "--", rel])
            if !r.ok { return ([], "FAIL: \(r.err.trimmed.cut(300))") }
            files = Array(Set(r.out.components(separatedBy: "\0"))).filter { !$0.isEmpty }      // git names a file with a merge conflict three times
        } else if !Files.isDir(base) {
            files = [rel]
        } else {
            files = (FileManager.default.enumerator(atPath: base)?.compactMap { $0 as? String } ?? [])
                .filter { !Files.isDir(Files.join(base, $0)) }.map { rel == "." ? $0 : Files.join(rel, $0) }
        }
        return (files.filter { !Workspace.isGit($0) }, nil)
    }

    /// Files under `rel` (git-ignored ones left out), optionally filtered by a glob (`*.swift`, `App/**/*View.swift`).
    @_spi(Internal) public static func list(_ root: String, _ rel: String, glob: String = "", limit: Int = 200) -> String {
        var (files, fail) = files(root, rel)
        if let fail { return fail }
        if !glob.isEmpty { files = files.filter(fits(glob, under: rel)) }
        files.sort()
        if files.isEmpty { return "OK: no files" + (glob.isEmpty ? "" : " match \(glob)") + " under \(rel)" }
        let n = max(1, min(limit, 500))
        if files.count <= n { return "OK: \(files.count) files\n" + files.joined(separator: "\n") }
        // too many to list: show the folders with their file counts instead
        var dirs: [String: Int] = [:]
        let depth = rel == "." ? 1 : rel.split(separator: "/").count + 1
        for f in files {
            let parts = f.split(separator: "/")
            dirs[parts.count > depth ? parts.prefix(depth).joined(separator: "/") + "/" : f, default: 0] += 1
        }
        let rows = dirs.sorted { $0.key < $1.key }.map { $0.key.hasSuffix("/") ? "\($0.key) (\($0.value) files)" : $0.key }
        return "OK: \(files.count) files; narrow with path or glob. Folders:\n" + rows.prefix(n).joined(separator: "\n")
    }

    /// Regex search (extended syntax) over tracked and untracked, non-ignored text files: `path:line:text`.
    @_spi(Internal) public static func search(_ root: String, _ pattern: String, rel: String = ".", glob: String = "", ignoreCase: Bool = false, limit: Int = 60) -> String {
        var pattern = pattern, ignoreCase = ignoreCase
        while pattern.hasPrefix("(?i)") { pattern.removeFirst(4); ignoreCase = true }   // agents write PCRE; extended regex has no inline flags
        if pattern.isEmpty { return "FAIL: empty pattern" }
        let base = Files.join(root, rel), glob = Files.isDir(base) ? glob : ""      // a file that is named needs no glob
        guard Files.exists(base) else { return "FAIL: \(rel) does not exist" }
        // --null: a path ends in a zero byte and is given as it is, also with a ":" or letters outside ASCII in it.
        let options = ["-n", "-I", "-E", "--null"] + (ignoreCase ? ["-i"] : []), folders = glob.contains("/")
        let r: ShResult, mine: (String) -> Bool
        if isRepo(root) {
            let under = rel == "." ? "" : rel.map { "\\*?[".contains($0) ? "\\\($0)" : "\($0)" }.joined() + "/"     // a folder can be named "[id]"
            let paths = glob.isEmpty ? [rel] : folders ? [":(glob)" + under + glob, ":(glob)" + glob] : [":(glob)" + under + "**/" + glob]
            r = Sh.run(["git", "-C", root, "grep", "--untracked"] + options + ["-e", pattern, "--"] + paths, timeout: 60)
            mine = { rel == "." ? !$0.hasPrefix("../") : $0 == rel || $0.hasPrefix(rel + "/") }     // a glob can lead anywhere in the repository
        } else {
            // grep knows a file's name only; a glob with folders is checked against the paths that it finds
            let name = glob.components(separatedBy: "/").last ?? "", fit = fits(glob, under: rel)
            r = Sh.run(["/usr/bin/grep", "-r", "--exclude-dir", ".git"] + options + (glob.isEmpty ? [] : ["--include", name]) + ["-e", pattern, "--", rel], cwd: root, timeout: 60)
            mine = { !folders || fit($0.hasPrefix("./") ? String($0.dropFirst(2)) : $0) }
        }
        let noGit = r.err.hasPrefix("xc")                        // xcrun or xcode-select: without developer tools `git` ends with 1, too
        if !r.ok, r.code != 1 || noGit { return "FAIL: \(r.err.trimmed.cut(300))" }
        var hits: [String] = [], files = Set<String>()
        for hit in r.out.lines {
            let path = String(hit.prefix { $0 != "\0" })
            if path.isEmpty || !mine(path) { continue }
            files.insert(path)
            hits.append(hit.replacingOccurrences(of: "\0", with: ":"))
        }
        if hits.isEmpty { return "OK: no matches" }
        let n = max(1, min(limit, 200))
        return "OK: \(hits.count) matches in \(files.count) files" + (hits.count > n ? " (first \(n); narrow with path or glob)" : "") + "\n"
            + hits.prefix(n).map { line($0, 260) }.joined(separator: "\n")
    }

    /// file_outline, file_read, file_list, file_search, file_write and file_edit inside `ws`.
    public static func tools(_ ws: Workspace) -> [FunctionTool] {
        let root = ws.root
        return [
            FunctionTool(name: "file_outline", desc: "Where things are in the code, for far less than reading it. path = a file: its declarations with their lines "
                 + "(Markdown: its headings); a folder (default all): each file's types. symbol = a name such as Shop.sell: only that declaration's source, with its "
                 + "comment. Swift, JavaScript, TypeScript, Python, GDScript, Markdown.", params: [.s("path", required: false), .s("symbol", required: false)]) { a in
                try outline(root, a["path"].s.isEmpty ? "." : try ws.path(a["path"].s).rel, symbol: a["symbol"].s)
            },
            FunctionTool(name: "file_read", desc: "Read a text file as numbered lines. offset = first line (default 1), limit = lines (default 150, max 400). "
                 + "Read only the range you need.", params: [.s("path"), .i("offset", ToolDispatch.offset), .i("limit", 1...maxRead)]) { a in
                let p = try ws.path(a["path"].s)
                return try read(p.full, p.rel, offset: a["offset"].optInt ?? 1, limit: a["limit"].optInt ?? 150)
            },
            FunctionTool(name: "file_list", desc: "List files under path (default the whole app folder; git-ignored files left out). glob filters, e.g. *.swift or App/**/*View.swift.",
                 params: [.s("path", required: false), .s("glob", required: false)]) { a in
                list(root, a["path"].s.isEmpty ? "." : try ws.path(a["path"].s).rel, glob: a["glob"].s)
            },
            FunctionTool(name: "file_search", desc: "Search file contents with an extended regular expression; returns path:line:text. path and glob narrow it.",
                 params: [.s("pattern"), .s("path", required: false), .s("glob", required: false), .b("ignore_case")]) { a in
                search(root, a["pattern"].s, rel: a["path"].s.isEmpty ? "." : try ws.path(a["path"].s).rel, glob: a["glob"].s, ignoreCase: a["ignore_case"].truthy)
            },
            FunctionTool(name: "file_write", desc: "Create a file or replace its whole content (inside your write scope). Prefer file_edit for changes.",
                 params: [.s("path"), .s("content")]) { a in
                let p = try ws.path(a["path"].s, write: true)
                return try write(p.full, p.rel, a["content"].s)
            },
            FunctionTool(name: "file_edit", desc: "Replace exact text in a file (inside your write scope). old must match once, including whitespace; all=true replaces "
                 + "every occurrence. Several changes to one file: pass edits=[{old,new,all?},…] instead; they apply in order, all or none.",
                 params: [],
                 schema: ["type": "object", "required": ["path"], "properties": [
                    "path": ["type": "string"], "old": ["type": "string"], "new": ["type": "string"], "all": ["type": "boolean"],
                    "edits": ["type": "array", "items": ["type": "object", "required": ["old", "new"],
                                                         "properties": ["old": ["type": "string"], "new": ["type": "string"], "all": ["type": "boolean"]]]]]]) { a in
                let p = try ws.path(a["path"].s, write: true)
                let edits = a["edits"].arr.isEmpty ? [a] : a["edits"].arr
                if edits.contains(where: { $0["old"].isNull || $0["new"].isNull }) { throw SwilError.value("each edit needs old and new") }
                return try edit(p.full, p.rel, edits.map { ($0["old"].s, $0["new"].s, $0["all"].truthy) })
            },
        ]
    }
}


/// One folder an agent works in. `path` refuses anything outside it and git internals, and asks `checkWrite` before a write.
public struct Workspace: Sendable {
    /// Already resolved (symlinks and `..` removed).
    public let root: String
    /// Throws when the relative path may not be written (the host's write scope).
    let checkWrite: @Sendable (String) throws -> Void

    /// Resolves tool paths under a root and applies an optional write authorization check.
    public init(root: String, checkWrite: @escaping @Sendable (String) throws -> Void = { _ in }) {
        self.root = Files.resolve(root)
        self.checkWrite = checkWrite
    }

    /// Resolve a repo-relative path; refuse anything outside the root or (for writes) outside the write scope.
    public func path(_ rel: String, write w: Bool = false) throws -> (full: String, rel: String) {
        if rel.isEmpty || rel.hasPrefix("/") || rel.contains("\0") { throw SwilError.value("path must be relative to the repository") }
        let full = Files.resolve(Files.join(root, rel))
        guard full == root || full.hasPrefix(root + "/") else { throw SwilError.value("path escapes the repository") }
        let r = full == root ? "." : String(full.dropFirst(root.count + 1))
        if Self.isGit(r) { throw SwilError.value("git internals are off limits") }
        if w, r == "." { throw SwilError.value("the repository root cannot be modified as a whole") }
        if w { try checkWrite(r) }
        return (full, r)
    }

    /// Whether a path lies in the `.git` of this folder or of a repository in it. The disk ignores case.
    static func isGit(_ rel: String) -> Bool { rel.lowercased().components(separatedBy: "/").contains(".git") }
}

/// Path globs: `*` within a folder, `**/` any folders (also none), `**` anything.
@_spi(Internal) public enum Glob: Sendable {
    @_spi(Internal) public static func rx(_ pattern: String) -> Rx {
        let rx = NSRegularExpression.escapedPattern(for: pattern).replacingOccurrences(of: "\\*\\*\\/", with: "(.*/)?")
            .replacingOccurrences(of: "\\*\\*", with: ".*").replacingOccurrences(of: "\\*", with: "[^/]*")
        return Rx("^" + rx + "$")
    }
}
#endif
