@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
@testable @_spi(Internal) import SwilChainTools
import XCTest

/// fw/05-tools: SwilChainTools stands alone. Tools are values in a registry with one dispatch path, and the file, terminal and web
/// implementations take their folder, sandbox policy, log and fetcher as injected values (no studio config).
final class ToolsFrameworkTests: Base {
    func testRegistryChecksRequiredArgumentsThenBoundsThenCalls() throws {
        var reg = ToolRegistry([FunctionTool(name: "count", desc: "d", params: [.s("q"), .i("k", 0...8)]) { a in "OK: \(a["q"].s) \(a["k"].int)" }])
        reg.register(FunctionTool(name: "count", desc: "shadowed", params: []) { _ in "FAIL: second" })
        XCTAssertEqual(reg.names, ["count", "count"])
        XCTAssertEqual(try reg.invoke("count", ["q": "x", "k": .int(Int.max)]), "OK: x 8")
        XCTAssertThrowsError(try reg.invoke("count", ["k": 1])) { XCTAssertEqual("\($0)", "missing argument 'q'") }
        XCTAssertThrowsError(try reg.invoke("nope", [:])) { XCTAssertEqual("\($0)", "unknown tool nope") }
        XCTAssertThrowsError(try reg.invoke("count", ["q": J(String(repeating: "x", count: ToolDispatch.maxText + 1))]))
        XCTAssertEqual(reg.only([]).names, [])
        XCTAssertEqual(reg.specs.first?.inputSchema.json["required"].strings, ["q"])
        XCTAssertNil(reg.specs.first?.inputSchema.json["properties"]["k"]["minimum"].str)    // bounds are enforced, never advertised
    }

    #if os(macOS)  // the file tools, terminals and programs, which iOS does not have
    func testFileToolsStayInsideTheWorkspaceAndAskBeforeWriting() throws {
        let ws = Workspace(root: tmp) { r in if !r.hasPrefix("docs/") { throw SwilError.value("\(r) is read-only") } }
        let reg = ToolRegistry(AgentFiles.tools(ws))
        XCTAssertEqual(reg.names, ["file_outline", "file_read", "file_list", "file_search", "file_write", "file_edit"])
        XCTAssertTrue(try reg.invoke("file_write", ["path": "docs/a.md", "content": "one\ntwo"]).hasPrefix("OK: created docs/a.md"))
        XCTAssertEqual(try reg.invoke("file_read", ["path": "docs/a.md", "offset": .int(Int.min)]), "OK: docs/a.md lines 1-2 of 2\n1\tone\n2\ttwo")
        XCTAssertThrowsError(try reg.invoke("file_write", ["path": "a.swift", "content": "x"])) { XCTAssertEqual("\($0)", "a.swift is read-only") }
        XCTAssertThrowsError(try ws.path("../x")) { XCTAssertEqual("\($0)", "path escapes the repository") }
        XCTAssertThrowsError(try ws.path(".GIT/config")) { XCTAssertEqual("\($0)", "git internals are off limits") }
        XCTAssertTrue(Glob.rx("App/**/*View.swift").test("App/A/B/MainView.swift"))
    }

    // A path that a search or a list gives can be read. A folder inside a repository leaves out what git ignores, as a repository does; one
    // that git ignores as a whole still shows its files.
    func testFilesAreFoundUnderTheirNamesInAnyFolderOfARepository() throws {
        let repo = Files.join(tmp, "repo")
        XCTAssertEqual(Sh.run(["git", "init", "-q", repo]).code, 0)
        try Files.write(Files.join(repo, ".gitignore"), "build/\n*.log\n")
        for folder in ["", "packages/app", "build/copy"] {
            let root = Files.join(repo, folder)
            try Files.write(Files.join(root, "Übersicht.swift"), "let größe = 1\n")
            try Files.write(Files.join(root, "debug.log"), "größe\n")
        }
        func answers(_ folder: String) throws -> [String] {
            let reg = ToolRegistry(AgentFiles.tools(Workspace(root: Files.join(repo, folder)))), glob: JSON = ["pattern": "größe", "glob": "*.swift"]
            return [try reg.invoke("file_list", ["path": ""]), try reg.invoke("file_search", glob), try reg.invoke("file_read", ["path": "Übersicht.swift"])]
        }
        let app = try answers("packages/app"), copy = try answers("build/copy"), found = "OK: 1 matches in 1 files\nÜbersicht.swift:1:let größe = 1"
        XCTAssertEqual(app, ["OK: 1 files\nÜbersicht.swift", found, "OK: Übersicht.swift lines 1-1 of 1\n1\tlet größe = 1"])
        XCTAssertEqual(copy[0], "OK: 2 files\ndebug.log\nÜbersicht.swift")
        XCTAssertEqual(copy[1].replacingOccurrences(of: "./", with: ""), found)
        XCTAssertEqual(try answers("")[1], "OK: 2 matches in 2 files\npackages/app/Übersicht.swift:1:let größe = 1\nÜbersicht.swift:1:let größe = 1")
    }

    // A repository can keep nothing of a folder but a placeholder, or not know it at all. git then names none of the files in it.
    func testAFolderThatItsRepositoryDoesNotTrackShowsItsFiles() throws {
        let repo = Files.join(tmp, "repo")
        func git(_ folder: String, _ args: String...) {
            let quiet = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
            XCTAssertEqual(Sh.run(["git", "-C", folder] + quiet + args).code, 0, "\(args)")
        }
        try Files.write(Files.join(repo, "data/.gitkeep"), "")
        try Files.write(Files.join(repo, ".gitignore"), "data/*\n!data/.gitkeep\n")
        git(repo, "init", "-q"); git(repo, "add", "."); git(repo, "commit", "-q", "-m", "x")
        let data = ToolRegistry(AgentFiles.tools(Workspace(root: Files.join(repo, "data"))))
        XCTAssertEqual(try data.invoke("file_write", ["path": "notes.md", "content": "hello"]), "OK: created notes.md (1 lines)")
        XCTAssertEqual(try data.invoke("file_list", ["path": ""]), "OK: 2 files\n.gitkeep\nnotes.md")
        XCTAssertTrue(try data.invoke("file_search", ["pattern": "hello"]).hasSuffix("notes.md:1:hello"))

        let work = Files.join(repo, "work"), inner = Files.join(work, "app")                // holds a repository of its own
        try Files.write(Files.join(inner, "main.swift"), "hello\n")
        git(inner, "init", "-q"); git(inner, "commit", "-q", "--allow-empty", "-m", "x")
        let above = ToolRegistry(AgentFiles.tools(Workspace(root: work)))
        for tracked in ["", "work/notes.md", "work/app"] {                                  // nothing of it, a file beside that one, and that one as a submodule
            if tracked == "work/notes.md" { try Files.write(Files.join(repo, tracked), "") }
            if !tracked.isEmpty { git(repo, "add", tracked); git(repo, "commit", "-q", "-m", "x") }
            XCTAssertEqual(try above.invoke("file_list", ["path": "", "glob": "*.swift"]), "OK: 1 files\napp/main.swift", tracked)
            XCTAssertTrue(try above.invoke("file_search", ["pattern": "hello", "glob": "*.swift"]).hasSuffix("app/main.swift:1:hello"), tracked)
        }
    }

    // Without an answer from git, "no files" and "no matches" would say what nobody knows.
    func testAListOrSearchThatFailsSaysSo() throws {
        try Files.write(Files.join(tmp, "a.txt"), "hello\n")
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: tmp)))
        XCTAssertEqual(try reg.invoke("file_search", ["pattern": "a\0b"]), "FAIL: /usr/bin/grep: an argument holds a zero byte")
        try Files.write(Files.join(tmp, ".git"), "gitdir: \(tmp)/gone\n")
        for (tool, args) in [("file_list", ["path": ""]), ("file_search", ["pattern": "hello"])] as [(String, JSON)] {
            let answer = try reg.invoke(tool, args)
            XCTAssertTrue(answer.hasPrefix("FAIL: fatal: "), answer)                        // the rest is git's wording, which differs by version
        }
    }

    // "no matches" for a glob that the tool's own description shows, for a folder whose name holds a glob's characters, and for a folder
    // that does not exist. A model takes each for "nothing uses it".
    func testASearchFindsWhatItsPathAndGlobName() throws {
        let plain = Files.join(tmp, "plain"), repo = Files.join(tmp, "repo")
        XCTAssertEqual(Sh.run(["git", "init", "-q", repo]).code, 0)
        for root in [plain, repo] {
            for file in ["App/MainView.swift", "App/Views/Deep/RowView.swift", "App/Views/Row.swift", "Tests/App/TestView.swift", "web/[id]/page.tsx", "web/i/page.tsx"] {
                try Files.write(Files.join(root, file), "hello\n")
            }
            let reg = ToolRegistry(AgentFiles.tools(Workspace(root: root)))
            func found(_ tool: String, _ args: JSON) throws -> [String] {
                let lines = try reg.invoke(tool, args).lines
                XCTAssertTrue(lines[0].hasPrefix("OK: \(lines.count - 1) "), "\(lines)")
                return lines.dropFirst().map { $0.replacingOccurrences(of: "./", with: "").replacingOccurrences(of: ":1:hello", with: "") }.sorted()
            }
            for (path, glob, files) in [("", "App/**/*View.swift", ["App/MainView.swift", "App/Views/Deep/RowView.swift"]),
                                        ("App", "App/**/*View.swift", ["App/MainView.swift", "App/Views/Deep/RowView.swift"]),
                                        ("App", "Views/*.swift", ["App/Views/Row.swift"]), ("web/[id]", "*.tsx", ["web/[id]/page.tsx"]),
                                        ("web/[id]", "", ["web/[id]/page.tsx"]), ("App/MainView.swift", "*.swift", ["App/MainView.swift"])] {
                XCTAssertEqual(try found("file_search", ["pattern": "hello", "path": J(path), "glob": J(glob)]), files, "\(root) \(path) \(glob)")
                XCTAssertEqual(try found("file_list", ["path": J(path), "glob": J(glob)]), files, "\(root) \(path) \(glob)")
            }
            XCTAssertEqual(try reg.invoke("file_search", ["pattern": "hello", "glob": "Views/*.swift"]), "OK: no matches")
            XCTAssertEqual(try reg.invoke("file_search", ["pattern": "hello", "path": "Ap"]), "FAIL: Ap does not exist")
            XCTAssertEqual(try reg.invoke("file_list", ["path": "Ap"]), "FAIL: Ap does not exist")
        }
    }

    // A line over the limit ended in the middle, and nothing said so: a model edits what it takes for the whole line.
    func testALineThatIsCutSaysSo() throws {
        let long = String(repeating: "a", count: 1_000)
        try Files.write(Files.join(tmp, "a.txt"), long + "\nb\n" + long.cut(400) + "\n")
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: tmp)))
        XCTAssertEqual(try reg.invoke("file_read", ["path": "a.txt"]),
                       "OK: a.txt lines 1-3 of 3\n1\t\(long.cut(400)) … cut, 600 more characters\n2\tb\n3\t\(long.cut(400))")
        let hit = try reg.invoke("file_search", ["pattern": "^a", "glob": "a.txt"]).lines.dropFirst().first ?? ""
        XCTAssertTrue(hit.hasSuffix("a … cut, \("./a.txt:1:".count + 1_000 - 260) more characters"), hit)
    }

    // The check took a new file behind a link for a file beside the link, and the write followed it: out of the folder, or into .git.
    func testALinkLeadsNoToolOutOfTheWorkspace() throws {
        let root = Files.join(tmp, "app"), outside = Files.join(tmp, "outside"), hooks = Files.join(root, ".git/hooks")
        for d in [Files.join(root, "docs/deep"), hooks, outside] { try Files.mkdir(d) }
        for (link, target) in [("out", outside), ("soon.md", "../../outside/soon.md"), ("hooks", "../.git/hooks"), ("in", "deep")] {
            try FileManager.default.createSymbolicLink(atPath: Files.join(root, "docs", link), withDestinationPath: target)
        }
        let asked = Locked<[String]>([])
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: root) { asked.v.append($0) }))
        for (path, why) in [("docs/out/new.md", "path escapes the repository"), ("docs/out/a/b/new.md", "path escapes the repository"),
                            ("docs/soon.md", "path escapes the repository"), ("docs/hooks/new", "git internals are off limits")] {
            XCTAssertThrowsError(try reg.invoke("file_write", ["path": J(path), "content": "x"]), path) { XCTAssertEqual("\($0)", why, path) }
        }
        XCTAssertEqual([Files.ls(outside), Files.ls(hooks), asked.v], [[], [], []])
        // a link within the folder works, and the write scope is asked about the real place
        XCTAssertEqual(try reg.invoke("file_write", ["path": "docs/in/a/new.md", "content": "x"]), "OK: created docs/deep/a/new.md (1 lines)")
        XCTAssertEqual(asked.v, ["docs/deep/a/new.md"])
    }

    // Only the .git of the workspace itself was off limits. A hook in the one of a repository inside it runs on the next commit there.
    func testGitInternalsAreOffLimitsAtAnyDepth() throws {
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: tmp)))
        for path in ["vendor/lib/.git/hooks/post-checkout", "vendor/lib/.git", "vendor/.GIT/config"] {
            XCTAssertThrowsError(try reg.invoke("file_write", ["path": J(path), "content": "x"]), path) { XCTAssertEqual("\($0)", "git internals are off limits", path) }
        }
        XCTAssertEqual(try reg.invoke("file_write", ["path": "vendor/.github/x.git", "content": "x"]), "OK: created vendor/.github/x.git (1 lines)")
        XCTAssertEqual(Sh.run(["git", "init", "-q", Files.join(tmp, "vendor/lib")]).code, 0)
        XCTAssertEqual(Sh.run(["git", "-C", Files.join(tmp, "vendor/lib"), "remote", "add", "origin", "https://me:hush@git.test/lib"]).code, 0)
        XCTAssertEqual(try reg.invoke("file_search", ["pattern": "hush"]), "OK: no matches")
        XCTAssertEqual(try reg.invoke("file_list", ["path": ""]), "OK: 1 files\nvendor/.github/x.git")
    }

    // git reads a glob from the folder that it runs in, so "../" led to the files of the repository around the workspace.
    func testAGlobLeadsNoSearchOutOfTheWorkspace() throws {
        let repo = Files.join(tmp, "repo"), app = Files.join(repo, "packages/app")
        XCTAssertEqual(Sh.run(["git", "init", "-q", repo]).code, 0)
        try Files.write(Files.join(repo, "secret.txt"), "hello from outside\n")
        try Files.write(Files.join(app, "docs/a.txt"), "hello\n")
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: app)))
        for (path, glob) in [("", "../../*.txt"), ("docs", "../../../*.txt"), ("docs", "../../*.txt"), ("", "docs/../../../*.txt"), ("", repo + "/*.txt")] {
            let answer = try reg.invoke("file_search", ["pattern": "hello", "path": J(path), "glob": J(glob)])
            XCTAssertFalse(answer.contains("outside:") || answer.contains("from outside"), "\(glob): \(answer)")
        }
        XCTAssertEqual(try reg.invoke("file_search", ["pattern": "hello", "glob": "docs/*.txt"]), "OK: 1 matches in 1 files\ndocs/a.txt:1:hello")
    }

    // The way of a link can lead through something missing, back up, and over many other links. What it leads to in the end counts.
    func testALinkIsFollowedToItsEnd() throws {
        let root = Files.join(tmp, "app"), outside = Files.join(tmp, "outside"), git = Files.join(root, ".git")
        for d in [Files.join(root, "p"), git, outside] { try Files.mkdir(d) }
        try Files.write(Files.join(outside, "secret.txt"), "the secret")
        let chain = (1..<40).map { ("c\($0)", "c\($0 + 1)") } + [("c40", "../outside/new.txt")]
        for (link, target) in chain + [("a", "missing/../p"), ("p/leak", "../../outside/secret.txt"), ("p/out", "../../outside"), ("p/g", "../.git"),
                                       ("\u{301}x", "../outside"), ("round", "about"), ("about", "round")] {
            try FileManager.default.createSymbolicLink(atPath: Files.join(root, link), withDestinationPath: target)
        }
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: root)))
        for path in ["a/leak", "p/leak", "c1"] {
            XCTAssertThrowsError(try reg.invoke("file_read", ["path": J(path)]), path) { XCTAssertEqual("\($0)", "path escapes the repository", path) }
        }
        for (path, why) in [("c1", "path escapes the repository"), ("a/out/new.md", "path escapes the repository"), ("\u{301}x/new.md", "path escapes the repository"),
                            ("a/g/config", "git internals are off limits")] {
            XCTAssertThrowsError(try reg.invoke("file_write", ["path": J(path), "content": "x"]), path) { XCTAssertEqual("\($0)", why, path) }
        }
        XCTAssertThrowsError(try reg.invoke("file_read", ["path": "round"]))                 // links in a circle lead nowhere
        XCTAssertEqual([Files.ls(outside), Files.ls(git)], [["secret.txt"], []])
        XCTAssertEqual(try reg.invoke("file_write", ["path": "a/new.md", "content": "x"]), "OK: created p/new.md (1 lines)")
    }

    // A link can hide where it leads, and the system goes through it all the same. An agent that also has a terminal can make one.
    func testALinkThatCannotBeReadLeadsNoToolOutOfTheWorkspace() throws {
        let root = Files.join(tmp, "app"), outside = Files.join(tmp, "outside")
        for d in ["in", "held", "a/b"] { try Files.mkdir(Files.join(root, d)) }
        try Files.write(Files.join(outside, "secret.txt"), "the secret")
        try Files.write(Files.join(root, "in/own.txt"), "mine")
        for (link, target) in [("mode", "../outside"), ("file", "../outside/secret.txt"), ("acl", "../outside"), ("new", "../outside/new.txt"), ("twice", "mode"),
                               ("held/link", "../../outside"), ("a/b/held", "../../held"), ("own", "in")] {
            try FileManager.default.createSymbolicLink(atPath: Files.join(root, link), withDestinationPath: target)
        }
        func chmod(_ args: String...) { XCTAssertEqual(Sh.run(["/bin/chmod"] + args, cwd: root).code, 0, "\(args)") }
        chmod("-h", "000", "mode", "file", "new", "a/b/held", "own")
        chmod("-h", "+a", "everyone deny readattr,readsecurity,read", "acl")
        chmod("+a", "everyone deny readattr,readsecurity", "held")
        defer { chmod("-N", "held") }
        let reg = ToolRegistry(AgentFiles.tools(Workspace(root: root)))
        for path in ["mode/secret.txt", "file", "acl/secret.txt", "twice/secret.txt", "held/link/secret.txt", "a/b/held/link/secret.txt"] {
            XCTAssertThrowsError(try reg.invoke("file_read", ["path": J(path)]), path) { XCTAssertEqual("\($0)", "path escapes the repository", path) }
        }
        for path in ["mode/x", "file", "acl/x", "new", "new/x", "twice/x", "held/link/x", "a/b/held/link/x"] {
            XCTAssertThrowsError(try reg.invoke("file_write", ["path": J(path), "content": "x"]), path) { XCTAssertEqual("\($0)", "path escapes the repository", path) }
        }
        XCTAssertEqual([Files.ls(outside), [Files.read(Files.join(outside, "secret.txt")) ?? ""]], [["secret.txt"], ["the secret"]])
        XCTAssertEqual(try reg.invoke("file_read", ["path": "own/own.txt"]), "OK: in/own.txt lines 1-1 of 1\n1\tmine")
    }

    // A path of a few thousand folders ended the app: each took a part of the stack of the thread that the tool ran on.
    func testAPathOfThousandsOfFoldersIsResolved() {
        let done = DispatchSemaphore(value: 0), rel = Locked(""), ws = Workspace(root: tmp), long = String(repeating: "a/", count: 20_000) + "x"
        DispatchQueue.global().async {
            rel.v = (try? ws.path(long, write: true).rel) ?? "refused"
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(rel.v, long)
    }

    // /tmp is a link, so a folder in it has two names, and a host may give either.
    func testAWorkspaceMayBeGivenThroughALink() throws {
        let real = Files.join(tmp, "real"), alias = Files.join(tmp, "alias")
        try Files.mkdir(real)
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: "real")
        for (i, root) in [real, alias, "/private" + real].enumerated() {
            let ws = Workspace(root: root), reg = ToolRegistry(AgentFiles.tools(ws))
            XCTAssertEqual(ws.root, real)
            XCTAssertEqual(try reg.invoke("file_write", ["path": J("n\(i).md"), "content": "x"]), "OK: created n\(i).md (1 lines)")
            XCTAssertEqual(try reg.invoke("file_read", ["path": J("n\(i).md")]), "OK: n\(i).md lines 1-1 of 1\n1\tx")
        }
    }

    // offset near Int.max overflowed `from + n - 1` and trapped, killing the role MCP server.
    func testReadHugeOffsetIsAnErrorNotACrash() throws {
        let f = Files.join(tmp, "a.txt")
        try Files.write(f, "one\ntwo\n")
        XCTAssertEqual(try AgentFiles.read(f, "a.txt", offset: Int.max), "FAIL: a.txt has 2 lines")
    }

    func testSandboxProfileFollowsItsPolicy() {
        let policy = Locked(SandboxPolicy(writeDirs: ["~/extra-w"], readDenied: ["/private/var/host-data"]))
        let box = Sandbox { policy.v }
        let p = box.profile(root: tmp)
        XCTAssertTrue(p.contains("(subpath \"\(NSHomeDirectory())/extra-w\")") && p.contains("/private/var/host-data") && p.contains("deny network-outbound"), p)
        policy.v.network = true
        XCTAssertFalse(box.profile(root: tmp).contains("network-outbound"))
        policy.v.enabled = false
        XCTAssertEqual(box.shell("pwd", root: tmp), ["/bin/zsh", "-c", "pwd"])
    }
    #endif

    func testWebToolsUseTheInjectedFetcherAndSearchURL() throws {
        let asked = Locked<[String]>([])
        let web = WebTools(fetch: { asked.v.append($0); return (200, Data("<p>hi sk-abcdefghijklmnopqrstuv</p>".utf8)) }, searchURL: { "https://s.example.com/?q=" })
        let page = try ToolRegistry(web.tools).invoke("web_fetch", ["url": "https://example.com/"])
        XCTAssertTrue(page.hasSuffix("hi <redacted>"), page)
        XCTAssertTrue(try web.search("a b").hasPrefix("FAIL: no results"))
        XCTAssertEqual(asked.v, ["https://example.com/", "https://s.example.com/?q=a%20b"])
        XCTAssertThrowsError(try web.fetch("http://10.0.0.1/"))
    }

    // The check read only how the host was spelled, so another spelling of 127.0.0.1, or a name for it, reached servers on this Mac.
    func testWebFetchReachesNoLocalServerHoweverItIsSpelled() throws {
        let hits = Locked(0)
        let listener = try HTTPServer.listen(port: 0, queue: DispatchQueue(label: "tools.local")) { _ in
            hits.withValue { $0 += 1 }
            return .html("private")
        }
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port), search = { @Sendable in "http://127.0.0.1:\(port)/?q=" }
        let wrapped = WebTools(fetch: { try WebTools.httpFetch($0) }, searchURL: search)
        let onAnotherThread = WebTools(fetch: { url in                                      // a host's rate limiter, for example
            let page = Locked<Result<(status: Int, data: Data), any Error>?>(nil), done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async { page.v = Result { try WebTools.httpFetch(url) }; done.signal() }
            done.wait()
            return try page.v!.get()
        }, searchURL: search)
        for (i, web) in [WebTools(searchURL: search), wrapped, onAnotherThread].enumerated() {
            for host in ["127.0.0.1", "0x7f.1", "0x7f.0.0.1", "127.0.0.0x1", "localhost.", "[::ffff:127.0.0.1]", "１２７.0.0.1"] {
                XCTAssertThrowsError(try web.fetch("http://\(host):\(port)/"), "\(i) \(host)") {
                    XCTAssertEqual("\($0)", "local and private addresses are off limits", "\(i) \(host)")
                }
            }
        }
        XCTAssertEqual(hits.v, 0)
        XCTAssertThrowsError(try WebTools.httpFetch("http://0x7f.1:\(port)/"))
        XCTAssertEqual(hits.v, 0)
        // What the host itself asks for may be local: its search endpoint, and an address that it writes as one.
        for web in [WebTools(searchURL: search), wrapped, onAnotherThread] {
            XCTAssertEqual(try web.search("swift"), "FAIL: no results (the search page may have changed or blocked the request)")
        }
        XCTAssertTrue(try WebTools(searchURL: { "http://0x7f.1:\(port)/?q=" }).search("swift").hasPrefix("FAIL: no results"))
        XCTAssertEqual(try WebTools.httpFetch("http://127.0.0.1:\(port)/").status, 200)
        XCTAssertEqual(hits.v, 5)
    }

    func testLocalAddressRanges() throws {
        func local(_ address: String) throws -> Bool {
            var v4 = in_addr(), v6 = in6_addr()
            if inet_pton(AF_INET, address, &v4) == 1 { return WebTools.isLocal(withUnsafeBytes(of: v4) { Array($0) }) }
            XCTAssertEqual(inet_pton(AF_INET6, address, &v6), 1, address)
            return WebTools.isLocal(withUnsafeBytes(of: v6) { Array($0) })
        }
        for address in ["0.0.0.0", "10.1.2.3", "100.64.0.1", "100.127.255.255", "127.0.0.1", "127.255.255.254", "169.254.169.254", "172.16.0.1", "172.31.255.255",
                        "192.168.1.1", "224.0.0.251", "255.255.255.255", "::", "::1", "::ffff:192.168.1.1", "64:ff9b::10.0.0.1", "fe80::1", "fd12::1", "fc00::1", "ff02::fb"] {
            XCTAssertTrue(try local(address), address)
        }
        for address in ["1.1.1.1", "9.255.255.255", "11.0.0.1", "100.63.255.255", "100.128.0.1", "126.255.255.255", "128.0.0.1", "169.253.1.1", "172.15.0.1", "172.32.0.1",
                        "192.167.1.1", "192.169.1.1", "198.18.0.1", "223.255.255.255", "::ffff:1.1.1.1", "64:ff9b::1.1.1.1", "2606:4700:4700::1111", "2001:db8::1"] {
            XCTAssertFalse(try local(address), address)
        }
    }

    // Every opening tag searched the rest of the page for an end that was not there: 100 KB of "<nav>" took 23 s and nothing could
    // stop it, so a page near the 3 MB limit held the agent for hours.
    func testABrokenPageTakesNoLongerThanAnyOther() throws {
        for piece in ["<nav>", "<!--", "<", "<script ", "<br ", "</nav ", "<form></nav>"] {
            let page = Data(("<p>Hello</p>" + String(repeating: piece, count: 60_000 / piece.count)).utf8), t0 = now()
            let text = try WebTools(fetch: { _ in (200, page) }).fetch("https://example.com/")
            XCTAssertLessThan(now() - t0, 3, piece)
            XCTAssertTrue(text.contains("Hello"), "\(piece): \(text.cut(200))")
        }
    }

    func testPageTextDropsWhatNobodyReadsAndDecodesOnce() {
        let page = """
        <html><HEAD><title>t</title><script>if (a < b) { x = "</p>" }</script></HEAD><body><header>Top</header><nav>menu <form>f</form></nav>
        <!-- <p>old</p> --><h2 class="x">Saving</h2><p>One &amp;lt;tag&amp;gt; &lt;b&gt;</p><ul><li>a<li>b</ul><svg><path/></svg >a > b<iframe>never closed
        """
        XCTAssertEqual(WebTools.plain(page), "Top\n\n# Saving\nOne &lt;tag&gt; <b>\n- a- b a > bnever closed")
    }

    // The limit cut a page inside a character, and the whole page was then read as Latin-1.
    func testALongPageCutInsideACharacterKeepsItsText() throws {
        let page = Data(("x" + String(repeating: "é", count: 1_600_000)).utf8)
        let text = try WebTools(fetch: { _ in (200, page) }).fetch("https://example.com/", max: 200)
        XCTAssertTrue(text.hasSuffix("\nx" + String(repeating: "é", count: 199)), String(text.suffix(40)))
    }

    // Latin-1 accepts any bytes, so a PDF or an image came back as "OK" with thousands of characters of noise.
    func testAFileThatIsNotTextIsAFailure() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52])
        XCTAssertEqual(try WebTools(fetch: { _ in (200, png) }).fetch("https://example.com/logo.png"), "FAIL: the page is not text")
        let latin1 = try WebTools(fetch: { _ in (200, Data([0x63, 0x61, 0x66, 0xE9])) }).fetch("https://example.com/")
        XCTAssertTrue(latin1.hasSuffix("\ncafé"), latin1)
    }

    #if os(macOS)  // the file tools, terminals and programs, which iOS does not have
    func testTerminalLogsThroughItsInjectedSink() throws {
        let lines = Locked<[String]>([])
        let term = AgentTerm(root: tmp, sandbox: Sandbox { SandboxPolicy(enabled: false) }, log: { lines.v.append($0) })
        XCTAssertEqual(try ToolRegistry(term.tools).invoke("term_run", ["command": "echo hi", "lines": .int(Int.max)]), "OK: exit 0\nhi")
        XCTAssertEqual(lines.v.first, "🖥 $ echo hi")
        XCTAssertTrue(lines.v.last?.hasPrefix("🖥 exit 0") == true)
    }
    #endif
}
