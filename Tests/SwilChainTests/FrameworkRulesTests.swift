// SwilChain framework rules (studio/FRAMEWORK.md): a framework target never sees the studio. Package.swift may give each SwilChain
// target only the dependencies the plan's graph allows, its sources may import only those plus their system modules, and no source
// reads studio config, the studio database or ~/.game-studio, or keeps mutable global state. Every SwilChain target builds in Swift 6
// language mode, and each `@unchecked Sendable` and thread-bound lock (NSLock, NSCondition, DispatchSemaphore) states its reason.
import Foundation
import XCTest

enum FrameworkRules {
    /// The dependency graph in FRAMEWORK.md ("Targets and dependency graph"). A new target must be added here and there first.
    static let allowedDeps: [String: Set<String>] = [
        "SwilChainCore": [], "SwilChainStore": ["SwilChainCore"], "SwilChainTrace": ["SwilChainCore", "SwilChainStore"],
        "SwilChainAgents": ["SwilChainCore", "SwilChainBackends"], "SwilChainEmbed": ["SwilChainCore"], "SwilChainRAG": ["SwilChainCore", "SwilChainStore"],
        "SwilChainMemory": ["SwilChainCore"], "SwilChainTools": ["SwilChainCore"], "SwilChainMCP": ["SwilChainCore", "SwilChainTools", "SwilChainHTTP"],
        "SwilChainBackends": ["SwilChainCore"], "SwilChainHTTP": ["SwilChainCore"], "SwilChainA2A": ["SwilChainCore", "SwilChainHTTP", "SwilChainAgents"],
        "SwilChainFoundationModels": ["SwilChainCore"],
    ]
    static let baseImports: Set<String> = ["Foundation", "Dispatch", "Darwin", "os"]
    /// System modules beyond Foundation, per target (the graph's "+ sqlite3 / CoreML / Accelerate / Network / CryptoKit").
    static let systemImports: [String: Set<String>] = [
        "SwilChainCore": ["CryptoKit"], "SwilChainStore": ["SQLite3"], "SwilChainEmbed": ["CoreML", "Accelerate"], "SwilChainRAG": ["Accelerate"],
        "SwilChainHTTP": ["Network", "Security"], "SwilChainFoundationModels": ["FoundationModels"],
    ]
    /// Studio names a framework source may not use (`Config.` and `DB.` as whole names, so `SandboxConfig.` is fine).
    static let forbidden: [(String, NSRegularExpression)] = ["(?<![A-Za-z0-9_])Config\\.", "(?<![A-Za-z0-9_])DB\\.", "StudioCore", "\\.game-studio",
                                                             "GAME_STUDIO_HOME", "gsHome", "nonisolated\\(unsafe\\)"].map {
        ($0.replacingOccurrences(of: "(?<![A-Za-z0-9_])", with: "").replacingOccurrences(of: "\\", with: ""), try! NSRegularExpression(pattern: $0))
    }
    static let storedStaticVar = try! NSRegularExpression(pattern: "\\b(static|class)\\s+var\\s+\\w+\\s*(:[^={]*)?(=|$)")
    /// Code that must carry a reason comment on the same line (FRAMEWORK.md, step 11).
    static let needsReason: [(code: String, reason: String)] = [("@unchecked Sendable", "// unchecked:"), ("NSLock()", "// thread-bound:"),
                                                               ("NSCondition()", "// thread-bound:"), ("DispatchSemaphore(", "// thread-bound:")]
    static let importLine = try! NSRegularExpression(pattern: "^\\s*(?:@\\w+(?:\\([^)]*\\))?\\s+)*import\\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\\s+)?([A-Za-z_][A-Za-z0-9_]*)")

    /// Index of the bracket that closes the one at `open` (string literals skipped).
    static func closing(_ s: [Character], _ open: Int) -> Int {
        var depth = 0, i = open, quoted = false
        while i < s.count {
            let c = s[i]
            if quoted { if c == "\\" { i += 1 } else if c == "\"" { quoted = false } }
            else if c == "\"" { quoted = true }
            else if c == "(" || c == "[" { depth += 1 }
            else if c == ")" || c == "]" { depth -= 1; if depth == 0 { return i } }
            i += 1
        }
        return s.count - 1
    }

    /// Each target's name and dependency names (plain strings, `.target(name:)` or `.product(name:)`); nested calls are not targets.
    static func targets(_ manifest: String) -> [(name: String, deps: [String], body: String)] {
        let s = Array(manifest)
        var out: [(name: String, deps: [String], body: String)] = [], i = 0
        while i < s.count {
            guard let kind = [".target(", ".executableTarget(", ".testTarget("].first(where: { k in i + k.count <= s.count && String(s[i..<i + k.count]) == k }) else {
                i += 1; continue
            }
            let open = i + kind.count - 1, close = closing(s, open)
            let body = String(s[open...close])
            if let n = body.range(of: "^\\(\\s*name:\\s*\"[^\"]+\"", options: .regularExpression) {
                let name = body[n].components(separatedBy: "\"")[1]
                var deps: [String] = []
                if let d = body.range(of: "dependencies:\\s*\\[", options: .regularExpression) {
                    let b = Array(body), from = body.distance(from: body.startIndex, to: d.upperBound) - 1
                    deps = String(b[from...closing(b, from)]).components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
                }
                out.append((name, deps, body))
            }
            i = close + 1
        }
        return out
    }

    static func manifestViolations(_ manifest: String) -> [String] {
        var out: [String] = []
        for t in targets(manifest) {
            if ["SwilChainTests", "Examples"].contains(t.name) {
                for d in t.deps where !allowedDeps.keys.contains(d) && !(t.name == "SwilChainTests" && d == "Examples") { out.append("\(t.name) depends on \(d)") }
            } else if t.name.hasPrefix("SwilChain") {
                guard let ok = allowedDeps[t.name] else { out.append("\(t.name) is not in FRAMEWORK.md's graph"); continue }
                for d in t.deps where !ok.contains(d) { out.append("\(t.name) depends on \(d)") }
            }
        }
        return out
    }

    /// SwilChain targets (not their tests) that do not build in Swift 6 language mode.
    static func languageModeViolations(_ manifest: String) -> [String] {
        targets(manifest).filter { $0.name.hasPrefix("SwilChain") && $0.name != "SwilChainTests" && !$0.body.contains(".swiftLanguageMode(.v6)") }
            .map { "\($0.name) is not in Swift 6 language mode" }
    }

    /// Rule breaks in one source file of `target`. Whole-line comments are skipped; code and strings are checked.
    static func sourceViolations(target: String, file: String, _ source: String) -> [String] {
        var out: [String] = []
        let imports = baseImports.union(systemImports[target] ?? []).union(allowedDeps[target] ?? [])
        for (n, raw) in source.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") || line.hasPrefix("*") || line.hasPrefix("/*") { continue }
            let where_ = "\(file):\(n + 1)"
            let r = NSRange(location: 0, length: (line as NSString).length)
            for (name, rx) in forbidden where rx.firstMatch(in: line, range: r) != nil { out.append("\(where_) uses \(name)") }
            if storedStaticVar.firstMatch(in: line, range: r) != nil { out.append("\(where_) has a stored static var") }
            for (code, reason) in needsReason where line.contains(code) && !line.contains(reason) { out.append("\(where_) has \(code) without \(reason)") }
            if let m = importLine.firstMatch(in: line, range: r) {
                let module = (line as NSString).substring(with: m.range(at: 1))
                if !imports.contains(module) { out.append("\(where_) imports \(module)") }
            }
        }
        return out
    }
}

final class FrameworkRulesTests: XCTestCase {
    #if os(macOS)  // the package's own files are on the Mac that builds it, not on an iPhone
    static let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testPackageGivesFrameworkTargetsOnlyTheirAllowedDependencies() throws {
        let manifest = try String(contentsOf: Self.package.appendingPathComponent("Package.swift"), encoding: .utf8)
        XCTAssertTrue(FrameworkRules.targets(manifest).contains { $0.name == "SwilChainCore" }, "Package.swift was not parsed")
        XCTAssertEqual(FrameworkRules.manifestViolations(manifest), [])
        XCTAssertEqual(FrameworkRules.targets(manifest).filter { $0.name.hasPrefix("SwilChain") && $0.name != "SwilChainTests" }.count, FrameworkRules.allowedDeps.count)
        XCTAssertEqual(FrameworkRules.languageModeViolations(manifest), [])
    }

    func testFrameworkSourcesNeverSeeTheStudio() throws {
        let sources = Self.package.appendingPathComponent("Sources")
        let fm = FileManager.default
        var violations: [String] = []
        for target in try fm.contentsOfDirectory(atPath: sources.path).sorted() where target.hasPrefix("SwilChain") {
            XCTAssertNotNil(FrameworkRules.allowedDeps[target], "Sources/\(target) is not in FRAMEWORK.md's graph")
            let dir = sources.appendingPathComponent(target)
            for case let rel as String in fm.enumerator(atPath: dir.path) ?? NSEnumerator() where rel.hasSuffix(".swift") {
                let text = try String(contentsOf: dir.appendingPathComponent(rel), encoding: .utf8)
                violations += FrameworkRules.sourceViolations(target: target, file: "\(target)/\(rel)", text)
            }
        }
        XCTAssertEqual(violations, [])
    }
    #endif

    // The checker itself, on inputs with known answers, so the guard is trusted before any framework target exists.
    func testCheckerCatchesEachRule() {
        let manifest = """
        targets: [
            .target(name: "SwilChainCore"),
            .target(name: "SwilChainStore", dependencies: ["SwilChainCore"], linkerSettings: [.linkedLibrary("sqlite3")]),
            .target(name: "SwilChainRAG", dependencies: ["SwilChainCore", .target(name: "SwilChainStore"), "StudioCore"]),
            .target(name: "SwilChainAgents", dependencies: ["SwilChainCore", "SwilChainStore"]),
            .target(name: "SwilChainExtra"),
            .target(name: "StudioCore", dependencies: ["SwilChainCore", "SwilChainRAG"]),
            .testTarget(name: "SwilChainTests", dependencies: ["SwilChainCore", "StudioCore"]),
        ]
        """
        XCTAssertEqual(FrameworkRules.manifestViolations(manifest),
                       ["SwilChainRAG depends on StudioCore", "SwilChainAgents depends on SwilChainStore", "SwilChainExtra is not in FRAMEWORK.md's graph",
                        "SwilChainTests depends on StudioCore"])
        let bad = """
        import Foundation
        @testable import StudioCore
        import SwilChainStore
        @_spi(Internal) import CoreML
        import struct SwilChainCore.JSON
        // a comment may say Config. or DB. or StudioCore
        public enum X {
            static var cache: [String: Int] = [:]
            public static var current: Int { 1 }
            static let fixed = 3
            nonisolated(unsafe) static let shared = 1
            static var hook: ((Int) -> Void)?
            func f() { _ = Config.get("x"); _ = DB.q("x"); _ = "~/.game-studio"; _ = ProcessInfo.processInfo.environment["GAME_STUDIO_HOME"] }
        }
        """
        XCTAssertEqual(FrameworkRules.sourceViolations(target: "SwilChainAgents", file: "f.swift", bad),
                       ["f.swift:2 uses StudioCore", "f.swift:2 imports StudioCore", "f.swift:3 imports SwilChainStore", "f.swift:4 imports CoreML",
                        "f.swift:8 has a stored static var", "f.swift:11 uses nonisolated(unsafe)", "f.swift:12 has a stored static var",
                        "f.swift:13 uses Config.", "f.swift:13 uses DB.", "f.swift:13 uses .game-studio", "f.swift:13 uses GAME_STUDIO_HOME"])
        XCTAssertEqual(FrameworkRules.sourceViolations(target: "SwilChainEmbed", file: "e.swift", "import CoreML\nimport Accelerate\nimport SwilChainCore\n"), [])
    }

    func testCheckerCatchesLanguageModeAndUnstatedReasons() {
        let manifest = """
        // swift-tools-version:6.0
        targets: [
            .target(name: "SwilChainCore", swiftSettings: [.swiftLanguageMode(.v6)]),
            .target(name: "SwilChainStore", dependencies: ["SwilChainCore"], linkerSettings: [.linkedLibrary("sqlite3")]),
            .target(name: "SwilChainHTTP", dependencies: ["SwilChainCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
            .target(name: "StudioCore", dependencies: ["SwilChainCore"]),
            .testTarget(name: "SwilChainTests", dependencies: ["SwilChainCore"]),
        ],
        swiftLanguageModes: [.v5]
        """
        XCTAssertEqual(FrameworkRules.manifestViolations(manifest), [])
        XCTAssertEqual(FrameworkRules.languageModeViolations(manifest),
                       ["SwilChainStore is not in Swift 6 language mode", "SwilChainHTTP is not in Swift 6 language mode"])
        let src = """
        import os
        final class A: @unchecked Sendable {  // unchecked: state is guarded by lock
            let lock = NSLock()                // thread-bound: held across a blocking wait
            let cond = NSCondition()
            let sem = DispatchSemaphore(value: 0)  // waits
        }
        final class B: @unchecked Sendable {}
        // NSLock() in a comment is fine
        """
        XCTAssertEqual(FrameworkRules.sourceViolations(target: "SwilChainCore", file: "l.swift", src),
                       ["l.swift:4 has NSCondition() without // thread-bound:", "l.swift:5 has DispatchSemaphore( without // thread-bound:",
                        "l.swift:7 has @unchecked Sendable without // unchecked:"])
    }
}
