// Shared helpers: errors, regex, hashing, time, files, subprocesses, HTTP. `SwilError` is StudioCore's `StudioError` (typealias).
import CryptoKit
import Foundation
import os

/// A framework operation failure or a recoverable interruption of a run.
public enum SwilError: Error, CustomStringConvertible, Sendable {
    /// The run was cancelled.
    case cancelled
    /// The run is suspended until resumed.
    case paused
    /// External intervention is needed before the run can proceed.
    case blocked(String)
    /// A usage limit suspended the run until the indicated Unix time.
    case waitForQuota(until: Double, reason: String)
    /// The run is suspended pending the identified approval.
    case awaitingApproval(String)
    /// An approval operation failed.
    case approval(String)
    /// A release operation failed.
    case release(String)
    /// An external operation has an uncertain outcome.
    case ambiguous(String)
    /// A service connection or request failed.
    case transport(String)
    /// An input or structured output failed validation.
    case value(String)
    /// Execution failed for the supplied reason.
    case runtime(String)

    /// Human-readable reason for stopping the operation.
    public var description: String {
        switch self {
        case .cancelled: return "cancelled"
        case .paused: return "paused"
        case .blocked(let m), .approval(let m), .release(let m), .ambiguous(let m), .transport(let m), .value(let m), .runtime(let m): return m
        case .waitForQuota(_, let r): return r
        case .awaitingApproval(let id): return "waiting for owner approval \(id)"
        }
    }

    /// A stop that is not a failure: the run continues later (approval, quota reset, pause). Spans close ok with "waiting: ".
    public var isSuspension: Bool {
        switch self {
        case .awaitingApproval, .waitForQuota, .paused: return true
        default: return false
        }
    }
}

@_spi(Internal) public func now() -> Double { Date().timeIntervalSince1970 }

@_spi(Internal) public func fmtTime(_ ts: Double?, _ format: String, empty: String = "-") -> String {
    guard let ts = ts, ts != 0 else { return empty }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = format
    return f.string(from: Date(timeIntervalSince1970: ts))
}

@_spi(Internal) public func firstNonEmpty(_ c: String...) -> String { c.first { !$0.isEmpty } ?? "" }

@_spi(Internal) public func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }

extension String {
    @_spi(Internal) public func cut(_ n: Int) -> String { count <= n ? self : String(prefix(n)) }
    @_spi(Internal) public func tail(_ n: Int) -> String { count <= n ? self : String(suffix(n)) }
    @_spi(Internal) public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    // "\r\n" is a single Character, so it must be matched as a separator of its own
    @_spi(Internal) public var lines: [String] { isEmpty ? [] : split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map { $0.hasSuffix("\r") ? String($0.dropLast()) : String($0) } }
}

/// A compiled regular expression used to configure document filters and redaction.
public struct Rx: Sendable {
    let re: NSRegularExpression

    /// Compiles a valid Foundation regular expression. An invalid pattern is a programmer error.
    public init(_ pattern: String, ci: Bool = false, dotAll: Bool = false) {
        var o: NSRegularExpression.Options = []
        if ci { o.insert(.caseInsensitive) }
        if dotAll { o.insert(.dotMatchesLineSeparators) }
        re = try! NSRegularExpression(pattern: pattern, options: o)
    }

    private func groups(_ m: NSTextCheckingResult, _ ns: NSString) -> [String] {
        (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    /// Groups of the first match (index 0 = whole match; an unmatched group is "").
    @_spi(Internal) public func first(_ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return groups(m, ns)
    }

    @_spi(Internal) public func all(_ s: String) -> [[String]] {
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { groups($0, ns) }
    }

    /// Whether the expression matches any part of the string.
    public func test(_ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    @_spi(Internal) public func sub(_ s: String, _ replacement: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                    withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    @_spi(Internal) public func split(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = [], at = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            at = m.range.location + m.range.length
        }
        out.append(ns.substring(from: at))
        return out
    }
}

@_spi(Internal) public func sha256Hex(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

@_spi(Internal) public func hmacHex(key: Data, _ msg: String) -> String {
    HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)).map { String(format: "%02x", $0) }.joined()
}

@_spi(Internal) public func randomHex(_ bytes: Int) -> String {
    var g = SystemRandomNumberGenerator()
    return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
}

@_spi(Internal) public func hexData(_ hex: String) -> Data {
    var d = Data(), cs = Array(hex)
    if cs.count % 2 == 1 { cs.removeLast() }
    for i in stride(from: 0, to: cs.count, by: 2) { d.append(UInt8(String(cs[i...i + 1]), radix: 16) ?? 0) }
    return d
}

@_spi(Internal) public func uuid() -> String { UUID().uuidString.lowercased() }

/// Constant-time string comparison.
@_spi(Internal) public func sameDigest(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var d: UInt8 = 0
    for i in 0..<x.count { d |= x[i] ^ y[i] }
    return d == 0
}

@_spi(Internal) public enum Files: Sendable {
    @_spi(Internal) public static func read(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    @_spi(Internal) public static func write(_ path: String, _ text: String) throws {
        try mkdir((path as NSString).deletingLastPathComponent)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @_spi(Internal) public static func mkdir(_ path: String) throws {
        if !path.isEmpty { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
    }

    @_spi(Internal) public static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    @_spi(Internal) public static func isDir(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }

    @_spi(Internal) public static func executable(_ path: String) -> Bool { !isDir(path) && FileManager.default.isExecutableFile(atPath: path) }

    @_spi(Internal) public static func join(_ parts: String...) -> String {
        parts.dropFirst().reduce(parts.first ?? "") { $1.isEmpty ? $0 : ($0 as NSString).appendingPathComponent($1) }
    }

    @_spi(Internal) public static func ls(_ dir: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() }

    @_spi(Internal) public static func mtime(_ path: String) -> Double {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }

    @_spi(Internal) public static func size(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0 }

    /// Symlink-resolved absolute path, in the same form whether or not its last parts exist yet. Foundation alone resolves no link
    /// at all on the way to something missing, so a new file behind a link would seem to lie beside that link.
    @_spi(Internal) public static func resolve(_ path: String) -> String { resolve(path, links: 32) }

    private static func resolve(_ path: String, links: Int) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if url.path == "/" || exists(url.path) { return url.resolvingSymlinksInPath().path }
        let folder = resolve(url.deletingLastPathComponent().path, links: links)
        if links > 0, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {   // a link whose target is missing
            return resolve(target.hasPrefix("/") ? target : join(folder, target), links: links - 1)
        }
        return join(folder, url.lastPathComponent)
    }

    /// Append with owner-only permissions (the outbox holds approval codes).
    @_spi(Internal) public static func appendPrivate(_ path: String, _ text: String) throws {
        try mkdir((path as NSString).deletingLastPathComponent)
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { throw SwilError.runtime("cannot open \(path)") }
        defer { close(fd) }
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, bytes.count) }
    }
}

@_spi(Internal) public func environment() -> [String: String] { ProcessInfo.processInfo.environment }

@_spi(Internal) public func env(_ name: String) -> String? {
    guard let v = getenv(name) else { return nil }
    return String(cString: v)
}

@_spi(Internal) public struct ShResult: Sendable {
    @_spi(Internal) public var code: Int32
    @_spi(Internal) public var out: String
    @_spi(Internal) public var err: String
    @_spi(Internal) public var text: String { out + err }
    @_spi(Internal) public var ok: Bool { code == 0 }
    @_spi(Internal) public init(code: Int32, out: String, err: String) {
        self.code = code
        self.out = out
        self.err = err
    }
}

@_spi(Internal) public final class Box<T> { @_spi(Internal) public var v: T; @_spi(Internal) public init(_ v: T) { self.v = v } }

@_spi(Internal) public enum Sh: Sendable {
    static let once: Void = { signal(SIGPIPE, SIG_IGN); return () }()

    @_spi(Internal) public static func which(_ name: String) -> String? {
        if name.contains("/") { return Files.executable(name) ? name : nil }
        for d in (env("PATH") ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":") {
            let p = Files.join(String(d), name)
            if Files.executable(p) { return p }
        }
        return nil
    }

    static func make(_ args: [String], cwd: String?, env: [String: String]?) -> Process? {
        _ = once
        guard let first = args.first, let exe = which(first) ?? (first.contains("/") ? first : nil) else { return nil }
        let p = Process()
        command(p, exe, Array(args.dropFirst()))
        if let cwd = cwd, !cwd.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let env = env { p.environment = env }
        return p
    }

    /// Makes `p` run the program at `exe` with these arguments byte by byte. `Process` decomposes them: "ö" arrives as "o" and a
    /// combining mark, a Korean syllable as its letters, so a search for them finds nothing and a prompt is not what was written.
    /// Arguments that this would change go to a shell as escapes, and the shell then becomes the program.
    @_spi(Internal) public static func command(_ p: Process, _ exe: String, _ args: [String]) {
        let url = URL(fileURLWithPath: exe)
        p.executableURL = url
        p.arguments = args
        // The escapes must not push a long prompt past the size limit of a command line (1 MB with the environment).
        guard let script = script([url.path] + args), script.utf8.count < 800_000, Files.executable(url.path) else { return }
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-p", "-c", script]
    }

    /// The shell script that becomes this command; nil when `Process` changes none of it.
    private static func script(_ command: [String]) -> String? {
        var known: [Unicode.Scalar: Bool] = [:]
        func changes(_ u: Unicode.Scalar) -> Bool {
            if u.isASCII { return false }
            if let k = known[u] { return k }
            let s = String(u), mark = u.properties.canonicalCombiningClass != .notReordered
            let k = mark || !s.decomposedStringWithCanonicalMapping.unicodeScalars.elementsEqual(s.unicodeScalars)
            known[u] = k
            return k
        }
        guard command.contains(where: { $0.unicodeScalars.contains(where: changes) }) else { return nil }
        var script = "exec"
        for argument in command {
            script += " $'"
            for u in argument.unicodeScalars {
                if changes(u) {
                    for byte in String(u).utf8 { script += "\\" + String(byte, radix: 8) }
                } else {
                    if u == "'" || u == "\\" { script += "\\" }
                    script.unicodeScalars.append(u)
                }
            }
            script += "'"
        }
        return script
    }

    @_spi(Internal) public final class CancellationToken: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: false)
        @_spi(Internal) public init() {}
        @_spi(Internal) public func cancel() { value.withLock { $0 = true } }
        @_spi(Internal) public var isCancelled: Bool { value.withLock { $0 } }
    }

    /// Run to completion. A missing binary is exit code 127, a timeout 124. Cancelling `cancellation` kills the process tree
    /// (exit code -9); a token already cancelled never starts the command and also gives -9.
    @discardableResult
    @_spi(Internal) public static func run(_ args: [String], cwd: String? = nil, env: [String: String]? = nil, input: String? = nil, timeout: Double = 1800, cancellation: CancellationToken? = nil) -> ShResult {
        // The pool matters on long-lived threads (the app's Worker): without it the pipes' file handles are never released.
        return autoreleasepool { runPooled(args, cwd: cwd, env: env, input: input, timeout: timeout, cancellation: cancellation) }
    }

    private static func runPooled(_ args: [String], cwd: String?, env: [String: String]?, input: String?, timeout: Double, cancellation: CancellationToken?) -> ShResult {
        if cancellation?.isCancelled == true { return ShResult(code: -SIGKILL, out: "", err: "") }   // the code a cancelled run reports
        guard let p = make(args, cwd: cwd, env: env) else { return ShResult(code: 127, out: "", err: "\(args.first ?? "?"): command not found") }
        let o = Pipe(), e = Pipe()
        let i: Pipe? = input == nil ? nil : Pipe()
        p.standardOutput = o
        p.standardError = e
        p.standardInput = i ?? FileHandle.nullDevice
        // Wait on the termination signal, not waitUntilExit(): that polls the run loop and added ~60 ms to every short command.
        let exited = DispatchSemaphore(value: 0)               // thread-bound: run blocks its plain-thread caller until the child exits
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return ShResult(code: 127, out: "", err: "OSError: \(error.localizedDescription)") }
        let od = OSAllocatedUnfairLock(initialState: Data()), ed = OSAllocatedUnfairLock(initialState: Data())
        let timedOut = OSAllocatedUnfairLock(initialState: false), pid = p.processIdentifier
        let g = DispatchGroup()
        DispatchQueue.global().async(group: g) { let d = o.fileHandleForReading.readDataToEndOfFile(); od.withLock { $0 = d } }
        DispatchQueue.global().async(group: g) { let d = e.fileHandleForReading.readDataToEndOfFile(); ed.withLock { $0 = d } }
        let timer = DispatchWorkItem { timedOut.withLock { $0 = true }; Sh.killTree(pid) }  // children too, so none outlive the timeout
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        if let input = input {                                 // after arming the timer: a child that never reads stdin blocks this write
            try? i?.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? i?.fileHandleForWriting.close()
        }
        if let cancellation {
            while exited.wait(timeout: .now() + 0.05) == .timedOut {
                if cancellation.isCancelled { killTree(pid) }
            }
        } else {
            exited.wait()
        }
        timer.cancel()
        // Readers still blocked after 5 s (a grandchild kept the pipe open) keep their handle; everything else is closed now.
        if g.wait(timeout: .now() + 5) == .success { try? o.fileHandleForReading.close(); try? e.fileHandleForReading.close() }
        let code: Int32 = timedOut.withLock { $0 } ? 124 : (p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus)
        return ShResult(code: code, out: String(decoding: od.withLock { $0 }, as: UTF8.self), err: String(decoding: ed.withLock { $0 }, as: UTF8.self))
    }

    /// Run with stdout and stderr merged, handing each line to `onLine` (on the calling thread) while it runs. Killed with
    /// code 124 at `timeout`, or when it prints nothing for `idle` seconds (0 = never); `stalled` tells the two apart.
    @_spi(Internal) public static func stream(_ args: [String], cwd: String? = nil, timeout: Double, idle: Double = 0,
                              onLine: (String) -> Void) -> (result: ShResult, stalled: Bool) {
        guard let p = make(args, cwd: cwd, env: nil) else { return (ShResult(code: 127, out: "", err: "\(args.first ?? "?"): command not found"), false) }
        let o = Pipe()
        p.standardOutput = o
        p.standardError = o
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            try? o.fileHandleForReading.close(); try? o.fileHandleForWriting.close()   // nothing else closes a pipe that was never used
            return (ShResult(code: 127, out: "", err: "OSError: \(error.localizedDescription)"), false)
        }
        try? o.fileHandleForWriting.close()                    // only the child keeps the write end, so EOF arrives when it exits
        struct Shared { var buf = Data(), last = now(), eof = false }
        let shared = OSAllocatedUnfairLock(initialState: Shared()), out = o.fileHandleForReading
        Thread.detachNewThread {
            while true {
                let d = out.availableData
                shared.withLock { if d.isEmpty { $0.eof = true } else { $0.buf.append(d); $0.last = now() } }
                if d.isEmpty { break }
            }
            try? out.close()                                   // a grandchild holding the pipe keeps this thread, and the handle, alive
        }
        var all = "", pending = Data(), killed = false, stalled = false
        let t0 = now()
        func drain() {
            pending.append(shared.withLock { s in defer { s.buf.removeAll() }; return s.buf })
            while let nl = pending.firstIndex(of: 0x0a) {
                let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...nl)
                all += line + "\n"
                onLine(line)
            }
        }
        while p.isRunning {
            usleep(200_000)
            drain()
            let quiet = now() - shared.withLock { $0.last }
            if !killed && (now() - t0 > timeout || (idle > 0 && quiet > idle)) {
                stalled = now() - t0 <= timeout
                killed = true
                killTree(p.processIdentifier)
            }
        }
        let until = now() + 5                                 // a grandchild may hold the pipe open: give it 5 s
        while now() < until { if shared.withLock({ $0.eof }) { break }; usleep(50_000) }
        drain()
        if !pending.isEmpty { let line = String(decoding: pending, as: UTF8.self); all += line; onLine(line) }
        let code: Int32 = killed ? 124 : (p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus)
        return (ShResult(code: code, out: all, err: ""), stalled)
    }

    /// Signal a process and all its descendants. They are found first, because a child of an ended process has another parent, and
    /// signalled parents first: a shell whose child ends before it does goes on with its next command.
    static func killTree(_ pid: Int32, _ signal: Int32 = SIGKILL) {
        var all = [pid], i = 0
        while i < all.count {
            let found = children(all[i]).filter { !all.contains($0) }
            all += found
            i += 1
        }
        for p in all { kill(p, signal) }
    }

    /// The processes that this process started and that still run.
    private static func children(_ pid: Int32) -> [Int32] {
        let kind = UInt32(PROC_PPID_ONLY), size = MemoryLayout<pid_t>.size, room = proc_listpids(kind, UInt32(pid), nil, 0)
        guard room > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(room) / size)
        let used = proc_listpids(kind, UInt32(pid), &pids, room)
        return pids.prefix(max(0, Int(used)) / size).filter { $0 > 0 }
    }

    /// Start a process that outlives this one; its output is discarded.
    @discardableResult
    @_spi(Internal) public static func detach(_ args: [String], cwd: String? = nil, env: [String: String]? = nil) -> Bool {
        guard let p = make(args, cwd: cwd, env: env) else { return false }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return (try? p.run()) != nil
    }
}

/// A child process read line by line with timeouts (provider CLIs, `codex app-server`, the MCP server in tests).
@_spi(Internal) public final class LineProc: @unchecked Sendable {  // unchecked: queue and errText are guarded by cond; p and the pipes are let
    @_spi(Internal) public enum Next: Sendable { case line(String), eof, timeout }
    private let p: Process
    private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    private let cond = NSCondition()                           // thread-bound: next(timeout:) blocks its caller until a line arrives
    private var queue: [String?] = []
    private var errText = ""

    @_spi(Internal) public init?(_ args: [String], cwd: String? = nil, env: [String: String]? = nil) {
        guard let p = Sh.make(args, cwd: cwd, env: env) else { return nil }
        self.p = p
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        do { try p.run() } catch {                             // nothing else closes the six ends of pipes that were never used
            for pipe in [inPipe, outPipe, errPipe] { try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close() }
            return nil
        }
        let out = outPipe.fileHandleForReading, err = errPipe.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            var buf = Data()
            while true {
                let d = out.availableData
                if d.isEmpty { break }
                buf.append(d)
                while let nl = buf.firstIndex(of: 0x0a) {
                    self?.push(String(decoding: buf[buf.startIndex..<nl], as: UTF8.self))
                    buf.removeSubrange(buf.startIndex...nl)
                }
            }
            if !buf.isEmpty { self?.push(String(decoding: buf, as: UTF8.self)) }
            self?.push(nil)
            try? out.close()
        }
        Thread.detachNewThread { [weak self] in
            while true {
                let d = err.availableData
                if d.isEmpty { break }
                guard let me = self else { break }
                me.cond.lock()
                me.errText = (me.errText + String(decoding: d, as: UTF8.self)).tail(4000)
                me.cond.unlock()
            }
            try? err.close()
        }
    }

    deinit { try? inPipe.fileHandleForWriting.close() }       // a caller that never called closeInput()

    private func push(_ line: String?) {
        cond.lock()
        queue.append(line)
        cond.signal()
        cond.unlock()
    }

    @_spi(Internal) public var pid: Int32 { p.processIdentifier }

    @_spi(Internal) public var stderrTail: String {
        cond.lock()
        defer { cond.unlock() }
        return errText
    }

    @_spi(Internal) public func next(timeout: Double) -> Next {
        cond.lock()
        defer { cond.unlock() }
        let end = Date().addingTimeInterval(timeout)
        while queue.isEmpty { if !cond.wait(until: end) { return .timeout } }
        if let first = queue[0] {
            queue.removeFirst()
            return .line(first)
        }
        return .eof                                            // EOF stays queued
    }

    @_spi(Internal) public func write(_ text: String) { try? inPipe.fileHandleForWriting.write(contentsOf: Data(text.utf8)) }

    @_spi(Internal) public func closeInput() { try? inPipe.fileHandleForWriting.close() }

    /// SIGTERM to the process and all its descendants.
    @_spi(Internal) public func terminate() {
        if p.isRunning { Sh.killTree(pid, SIGTERM) }
    }

    /// Wait for exit; kill the process and its descendants after `timeout`. Returns the exit code (-9 when killed).
    @_spi(Internal) public func wait(timeout: Double) -> Int32 {
        let end = Date().addingTimeInterval(timeout)
        while p.isRunning, Date() < end { usleep(50_000) }
        if p.isRunning {
            Sh.killTree(pid)
            p.waitUntilExit()
            return -9
        }
        return p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus
    }
}

@_spi(Internal) public enum Http: Sendable {
    @_spi(Internal) public static func request(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                               timeout: Double = 30) async throws -> (status: Int, data: Data) {
        guard let u = URL(string: url) else { throw SwilError.value("bad URL \(url)") }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch { throw SwilError.transport(error.localizedDescription) }
    }

    /// Blocking request for plain-thread callers.
    @available(*, noasync)
    @_spi(Internal) public static func request(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                               timeout: Double = 30) throws -> (status: Int, data: Data) {
        try Blocking.wait { try await request(url, method: method, headers: headers, body: body, timeout: timeout) }
    }

    /// Downloads a page nobody vouches for, from a plain thread: its first `limit` bytes, within `timeout` seconds in all. `allow` is
    /// asked about the URL and about each redirect before it is requested, and what it throws ends the download. The time covers it
    /// too: a name server that never answers holds a lookup for 30 seconds, and nothing can cancel that.
    @available(*, noasync)
    @_spi(Internal) public static func page(_ url: String, headers: [String: String], timeout: Double, limit: Int,
                               allow: @escaping @Sendable (URL) throws -> Void) throws -> (status: Int, data: Data) {
        guard let u = URL(string: url) else { throw SwilError.value("bad URL \(url)") }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let redirects = Redirects(allow), request = req
        let page = try Blocking.wait(until: .now() + timeout) { () async throws -> (status: Int, data: Data) in
            try await Blocking.run { try allow(u) }
            let session = URLSession(configuration: .default)
            defer { session.invalidateAndCancel() }
            do {
                let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
                if let refusal = redirects.refusal { throw refusal }
                var data = Data()
                for try await byte in bytes.prefix(limit) { data.append(byte) }
                return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
            } catch { throw redirects.refusal ?? SwilError.transport(error.localizedDescription) }
        }
        guard let page else { throw SwilError.transport("The request timed out.") }
        return page
    }

    /// Follows the redirects of one download that `allow` lets through. It may block: each download has its own session and queue.
    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        let allow: @Sendable (URL) throws -> Void
        private let refused = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)
        var refusal: (any Error)? { refused.withLock { $0 } }
        init(_ allow: @escaping @Sendable (URL) throws -> Void) { self.allow = allow }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            do {
                if let url = request.url { try allow(url) }
                completionHandler(request)
            } catch {
                refused.withLock { $0 = error }
                completionHandler(nil)
            }
        }
    }
}

extension Process {
    /// SIGTERM, then SIGKILL if still running after `grace` seconds; returns once the process has exited.
    /// A launched app that ignores SIGTERM must not hang the work thread (its heartbeat would keep the repo lease forever).
    @_spi(Internal) public func stop(grace: Double = 5) {
        if isRunning { terminate() }
        let end = Date().addingTimeInterval(grace)
        while isRunning, Date() < end { usleep(50_000) }
        if isRunning { kill(processIdentifier, SIGKILL) }
        waitUntilExit()
    }
}
