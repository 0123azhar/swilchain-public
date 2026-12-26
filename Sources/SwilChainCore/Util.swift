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

/// The name that Git gives a file with this content (`git hash-object`).
@_spi(Internal) public func gitBlobHash(_ content: Data) -> String {
    var sha = Insecure.SHA1()
    sha.update(data: Data("blob \(content.count)\0".utf8))
    sha.update(data: content)
    return sha.finalize().map { String(format: "%02x", $0) }.joined()
}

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
    /// at all on the way to something missing, so a new file behind a link would seem to lie beside that link. When nobody can tell
    /// where a link leads, the result is a path in "/dev/null", which nothing can open and no folder holds.
    @_spi(Internal) public static func resolve(_ path: String) -> String {
        // By bytes, as the system reads a path: a combining mark after "/" makes one Character with it.
        func names(_ path: String) -> [String] { path.utf8.split(separator: UInt8(ascii: "/")).reversed().map { String(Substring($0)) } }
        /// Whether a path ends in a link, also in one that this process may not read.
        func isLink(_ place: String) -> Bool {
            let fd = open(place, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if fd < 0 { return errno == ELOOP }
            close(fd)
            return false
        }
        let given = URL(fileURLWithPath: path).standardizedFileURL.path
        var ahead = names(given), links = 0
        var folder: [String] = [], there = 0                   // the way so far without links, and how many of its parts exist
        var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
        while let name = ahead.popLast() {
            if name == "." { continue }
            if name == ".." {
                _ = folder.popLast()
                there = min(there, folder.count)
                continue
            }
            folder.append(name)
            guard there == folder.count - 1 else { continue }  // below something missing there are no links
            let place = "/" + folder.joined(separator: "/")
            errno = 0
            let count = readlink(place, &bytes, bytes.count), why = errno
            if count <= 0 {
                if why == EINVAL { there += 1 }                // it is there, and no link
                if [EINVAL, ENOENT, ENOTDIR, ENAMETOOLONG].contains(why) { continue }
                guard isLink(place) else { continue }          // nor can this process get to anything below it
                // A link can hide its target from this process, and the system goes through it all the same.
                let real = URL(fileURLWithPath: place).resolvingSymlinksInPath().path
                if real == place { return "/dev/null" + given }
                folder = names(real).reversed()
                there = folder.count
                continue
            }
            links += 1
            if links > 1000 { return given }                   // a loop: the system follows 32 links, so nothing can open this path
            let target = String(decoding: bytes[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            folder.removeLast()
            if target.utf8.first == UInt8(ascii: "/") { folder = []; there = 0 }
            ahead += names(target)
        }
        // Foundation's form of what exists: "/tmp", not "/private/tmp".
        let real = URL(fileURLWithPath: "/" + folder[..<there].joined(separator: "/")).resolvingSymlinksInPath().path
        return there == folder.count ? real : (real == "/" ? "" : real) + "/" + folder[there...].joined(separator: "/")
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

/// Cuts bytes that arrive in pieces into lines. It looks at each byte once, so a long line takes time in proportion to its length.
@_spi(Internal) public struct LineCutter: Sendable {
    private var begun = Data()                                 // the line still arriving
    @_spi(Internal) public init() {}

    /// The lines that `piece` completes, without their ends.
    @_spi(Internal) public mutating func add(_ piece: Data) -> [String] {
        var lines: [String] = [], from = piece.startIndex
        while let end = piece[from...].firstIndex(of: 0x0a) {
            lines.append(String(decoding: begun + piece[from..<end], as: UTF8.self))
            begun = Data()
            from = end + 1
        }
        begun.append(piece[from...])
        return lines
    }

    /// What came after the last line's end, "" for nothing.
    @_spi(Internal) public var rest: String { String(decoding: begun, as: UTF8.self) }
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

    #if os(macOS)  // iOS lets no app start another program
    /// nil for a program that is not there, and for arguments that no program can get (`unusable`).
    static func make(_ args: [String], cwd: String?, env: [String: String]?) -> Process? {
        guard let exe = program(args) else { return nil }
        let p = Process()
        command(p, exe, Array(args.dropFirst()), env: env)
        if let cwd = cwd, !cwd.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        return p
    }

    /// The program that a command names, as an absolute path; nil when it is not there or the arguments are `unusable`.
    private static func program(_ args: [String]) -> String? {
        _ = once
        guard let first = args.first, !unusable(args), let exe = which(first) ?? (first.contains("/") ? first : nil) else { return nil }
        return URL(fileURLWithPath: exe).path
    }

    /// Whether an argument holds a zero byte, which ends an argument. `Process` raises an exception for it that nothing in Swift can catch.
    private static func unusable(_ args: [String]) -> Bool { args.contains { $0.utf8.contains(0) } }

    /// The result of a command for which `make` gave nothing.
    private static func notStarted(_ args: [String]) -> ShResult {
        ShResult(code: 127, out: "", err: "\(args.first ?? "?"): " + (unusable(args) ? "an argument holds a zero byte" : "command not found"))
    }

    /// Makes `p` run the program at `exe` with these arguments byte by byte, in this environment (nil: the one of this process).
    /// `Process` decomposes arguments: "ö" arrives as "o" and a combining mark, a Korean syllable as its letters, so a search for them
    /// finds nothing and a prompt is not what was written. Arguments that this would change go to a shell as escapes, and the shell
    /// then becomes the program. That holds up to about 200 KB of such letters; a longer text arrives decomposed.
    @_spi(Internal) public static func command(_ p: Process, _ exe: String, _ args: [String], env: [String: String]? = nil) {
        let url = URL(fileURLWithPath: exe)
        p.executableURL = url
        p.arguments = args
        if let env { p.environment = env }
        // The escapes must not push a long prompt past the size limit of a command line (1 MB with the environment).
        guard let script = script([url.path] + args, env ?? environment()), script.utf8.count < 800_000, Files.executable(url.path) else { return }
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-p", "-c", script]
    }

    /// The shell script that becomes this command; nil when `Process` changes none of it. It is all ASCII: in some languages' encodings
    /// a shell takes the last byte of a letter and what follows it for one letter, also when that is the end of the quotes.
    private static func script(_ command: [String], _ env: [String: String]) -> String? {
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
        func quoted(_ text: String) -> String {
            var out = "$'"
            for byte in text.utf8 {
                if byte >= 0x80 { out += "\\" + String(byte, radix: 8) } else {
                    if byte == UInt8(ascii: "'") || byte == UInt8(ascii: "\\") { out += "\\" }
                    out.unicodeScalars.append(Unicode.Scalar(byte))
                }
            }
            return out + "'"
        }
        // macOS takes these variables from its own shell; the program gets them back.
        let loader = env.filter { $0.key.hasPrefix("DYLD_") && $0.key.unicodeScalars.allSatisfy { $0 == "_" || ("A"..."Z").contains($0) || ("0"..."9").contains($0) } }
        return (loader.map { "\($0.key)=\(quoted($0.value))" }.sorted() + ["exec"] + command.map(quoted)).joined(separator: " ")
    }

    #endif

    @_spi(Internal) public final class CancellationToken: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: false)
        @_spi(Internal) public init() {}
        @_spi(Internal) public func cancel() { value.withLock { $0 = true } }
        @_spi(Internal) public var isCancelled: Bool { value.withLock { $0 } }
    }

    #if os(macOS)
    /// Run to completion. A missing binary is exit code 127, a timeout 124. Cancelling `cancellation` kills the process tree
    /// (exit code -9); a token already cancelled never starts the command and also gives -9.
    @discardableResult
    @_spi(Internal) public static func run(_ args: [String], cwd: String? = nil, env: [String: String]? = nil, input: String? = nil, timeout: Double = 1800, cancellation: CancellationToken? = nil) -> ShResult {
        // The pool matters on long-lived threads (the app's Worker): without it the pipes' file handles are never released.
        return autoreleasepool { runPooled(args, cwd: cwd, env: env, input: input, timeout: timeout, cancellation: cancellation) }
    }

    /// One loop on the caller's thread starts the program, moves its input and output and waits for it. Nothing here may need a thread of
    /// the shared pool: when 64 callers on that pool waited for their commands, none was left to read what the commands wrote or to end
    /// them at their timeout. `Process` reports the end of a program through that pool, too.
    private static func runPooled(_ args: [String], cwd: String?, env: [String: String]?, input: String?, timeout: Double, cancellation: CancellationToken?) -> ShResult {
        if cancellation?.isCancelled == true { return ShResult(code: -SIGKILL, out: "", err: "") }   // the code a cancelled run reports
        guard let exe = program(args) else { return notStarted(args) }
        func uptime() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
        let events = kqueue()
        var pid: pid_t = 0, pipes: [Int32] = [], ours: [Int32] = []
        defer { if events >= 0 { close(events) } }
        // Our ends of the pipes: its output, its errors and, with an `input`, its input. The other ends are the program's.
        for i in 0..<(input == nil ? 2 : 3) {
            guard events >= 0, let ends = pipe() else { break }
            pipes += [ends.read, ends.write]
            ours.append(i == 2 ? ends.write : ends.read)
            _ = fcntl(ours[i], F_SETFL, O_NONBLOCK)
        }
        let theirs = pipes.filter { !ours.contains($0) }, complete = ours.count == (input == nil ? 2 : 3)
        let failed = complete ? spawn(exe, args, cwd: cwd, env: env, out: theirs[0], err: theirs[1], in: input == nil ? nil : theirs[2], &pid) : errno
        theirs.forEach { close($0) }
        if failed != 0 {
            ours.forEach { close($0) }
            return ShResult(code: 127, out: "", err: "OSError: \(String(cString: strerror(failed)))")
        }
        func watch(_ id: Int32, _ filter: Int32, _ notes: UInt32 = 0) -> Bool {
            var event = kevent(ident: UInt(id), filter: Int16(filter), flags: UInt16(EV_ADD), fflags: notes, data: 0, udata: nil)
            return kevent(events, &event, 1, nil, 0, nil) == 0
        }
        func shut(_ i: Int) { close(ours[i]); ours[i] = -1 }       // which also ends the watch
        for i in ours.indices { _ = watch(ours[i], i == 2 ? EVFILT_WRITE : EVFILT_READ) }
        var said = [Data(), Data()], rest = Array((input ?? "").utf8)[...], status: Int32 = 0, ended: Double?, timedOut = false
        func reap() {
            while waitpid(pid, &status, 0) < 0 { if errno != EINTR { status = 127 << 8; break } }
            ended = uptime()
        }
        if !watch(pid, EVFILT_PROC, NOTE_EXIT) { reap() }          // it has ended already
        if input?.isEmpty == true { shut(2) }
        let deadline = uptime() + timeout, room = 1 << 16, buffer = UnsafeMutableRawPointer.allocate(byteCount: room, alignment: 16)
        defer { buffer.deallocate() }
        var ready = Array(repeating: kevent(), count: 4)
        while ended == nil || ours.contains(where: { $0 >= 0 }) {
            var wait = 3600.0
            if let ended {                                         // a program that it left in the background keeps a pipe open: give it 5 s
                wait = ended + 5 - uptime()
                if wait <= 0 { break }
            } else {
                if !timedOut {
                    wait = min(wait, deadline - uptime())
                    if wait <= 0 { timedOut = true; killTree(pid); continue }       // children too, so none outlive the timeout
                }
                if let cancellation {
                    if cancellation.isCancelled { killTree(pid) }
                    wait = min(wait, 0.05)
                }
            }
            var pause = timespec(tv_sec: Int(wait), tv_nsec: Int((wait - wait.rounded(.down)) * 1e9))
            let count = kevent(events, nil, 0, &ready, Int32(ready.count), &pause)
            for event in ready.prefix(max(0, Int(count))) {
                if event.filter == Int16(EVFILT_PROC) { reap(); continue }
                guard let i = ours.firstIndex(of: Int32(event.ident)) else { continue }
                let n = i == 2 ? rest.withUnsafeBytes { write(ours[i], $0.baseAddress, $0.count) } : read(ours[i], buffer, room)
                if n < 0, errno == EAGAIN || errno == EINTR { continue }
                if n > 0, i == 2 { rest = rest.dropFirst(n) } else if n > 0 { said[i].append(buffer.assumingMemoryBound(to: UInt8.self), count: n) }
                if n <= 0 || i == 2 && rest.isEmpty { shut(i) }
            }
        }
        if ours.count > 2, ours[2] >= 0 { shut(2) }
        let held = ours.filter { $0 >= 0 }                         // still read, or what holds them would end at its next line
        if !held.isEmpty { Thread.detachNewThread { drain(held) } }
        let code: Int32 = timedOut ? 124 : status & 0x7f == 0 ? (status >> 8) & 0xff : -(status & 0x7f)
        return ShResult(code: code, out: String(decoding: said[0], as: UTF8.self), err: String(decoding: said[1], as: UTF8.self))
    }

    /// A pipe that no other program gets, clear of the numbers of the standard streams, which a host can have closed.
    private static func pipe() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [-1, -1]
        guard Darwin.pipe(&ends) == 0 else { return nil }
        let high = ends.map { fcntl($0, F_DUPFD_CLOEXEC, 3) }, why = errno
        ends.forEach { close($0) }
        if high.contains(-1) {
            high.filter { $0 >= 0 }.forEach { close($0) }
            errno = why
            return nil
        }
        return (high[0], high[1])
    }

    /// Starts a program the way `Process` does: in a group of its own, with the usual handling of every signal, and without any file of
    /// this process but the three streams. The program gets its arguments byte by byte. Returns 0 or an error number.
    private static func spawn(_ exe: String, _ args: [String], cwd: String?, env: [String: String]?, out: Int32, err: Int32, in input: Int32?, _ pid: inout pid_t) -> Int32 {
        var files: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?, none = sigset_t(), every = sigset_t()
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&files); posix_spawnattr_destroy(&attributes) }
        if let input { posix_spawn_file_actions_adddup2(&files, input, 0) } else { posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDWR, 0) }
        posix_spawn_file_actions_adddup2(&files, out, 1)
        posix_spawn_file_actions_adddup2(&files, err, 2)
        if let cwd, !cwd.isEmpty { posix_spawn_file_actions_addchdir_np(&files, cwd) }
        sigemptyset(&none)
        sigfillset(&every)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &every)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        let argv = ([exe] + args.dropFirst()).map { strdup($0) } + [nil], envp = (env ?? environment()).map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        return posix_spawn(&pid, exe, &files, &attributes, argv, envp)
    }

    /// Reads pipes to their end and closes them.
    private static func drain(_ pipes: [Int32]) {
        var left = pipes.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }, buffer = [UInt8](repeating: 0, count: 4096)
        while !left.isEmpty {
            _ = poll(&left, nfds_t(left.count), -1)
            left.removeAll { p in
                guard p.revents != 0 else { return false }
                let n = read(p.fd, &buffer, buffer.count)
                if n > 0 || n < 0 && (errno == EAGAIN || errno == EINTR) { return false }
                close(p.fd)
                return true
            }
        }
    }

    /// Run with stdout and stderr merged, handing each line to `onLine` (on the calling thread) while it runs. Killed with
    /// code 124 at `timeout`, or when it prints nothing for `idle` seconds (0 = never); `stalled` tells the two apart.
    @_spi(Internal) public static func stream(_ args: [String], cwd: String? = nil, timeout: Double, idle: Double = 0,
                              onLine: (String) -> Void) -> (result: ShResult, stalled: Bool) {
        guard let p = make(args, cwd: cwd, env: nil) else { return (notStarted(args), false) }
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
        var all = "", lines = LineCutter(), killed = false, stalled = false
        let t0 = now()
        func drain() {
            for line in lines.add(shared.withLock({ s in defer { s.buf = Data() }; return s.buf })) {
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
        if !lines.rest.isEmpty { all += lines.rest; onLine(lines.rest) }
        let code: Int32 = killed ? 124 : (p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus)
        return (ShResult(code: code, out: all, err: ""), stalled)
    }

    /// Signal a process and everything that it started, and return them. They are found first, because a child of an ended process has
    /// another parent, and signalled parents first: a shell whose child ends before it does goes on with its next command. One that
    /// ignores SIGTERM, as an interactive shell does, would do that too and is killed instead. What has lost its parent already, such
    /// as a program that a shell left in the background, is still in the group that `Process` made. When the process itself has
    /// `ended`, only those are signalled.
    @discardableResult
    static func killTree(_ pid: Int32, _ signal: Int32 = SIGKILL, ended: Bool = false) -> [Int32] {
        var all = ended ? [] : [pid], next = 0
        func follow() {
            while next < all.count {
                all += pids(PROC_PPID_ONLY, all[next]).filter { !all.contains($0) }
                next += 1
            }
        }
        follow()
        let group = !ended && getpgid(pid) == pid ? pids(PROC_PGRP_ONLY, pid) : orphans(of: pid)
        for other in group.sorted() where !all.contains(other) { all.append(other); follow() }
        for p in all { kill(p, signal == SIGTERM && ignores(p, signal) ? SIGKILL : signal) }
        return all
    }

    /// SIGTERM to a process and everything that it started, and SIGKILL to what still runs 5 seconds later. Returns at once.
    @_spi(Internal) public static func end(_ p: Process) {
        guard p.isRunning else { return }
        let pid = p.processIdentifier, asked = killTree(pid, SIGTERM)
        Thread.detachNewThread {
            let until = now() + 5
            func left() -> [Int32] { asked.filter { $0 == pid ? p.isRunning : kill($0, 0) == 0 } }
            while !left().isEmpty, now() < until { usleep(50_000) }
            for other in left() { killTree(other) }
        }
    }

    private static func ignores(_ pid: Int32, _ signal: Int32) -> Bool {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&name, 4, &info, &size, nil, 0) == 0 && size > 0 && info.kp_proc.p_sigignore & (1 << UInt32(signal - 1)) != 0
    }

    /// What a process has left in its group when it ended. No new process gets the id of a group that still has members, so when one
    /// has this id, the group is another one.
    static func orphans(of pid: Int32) -> [Int32] { getpgid(pid) < 0 ? pids(PROC_PGRP_ONLY, pid) : [] }

    /// The running processes with this parent (`PROC_PPID_ONLY`) or in this group (`PROC_PGRP_ONLY`).
    static func pids(_ kind: Int32, _ id: Int32) -> [Int32] {
        let size = MemoryLayout<pid_t>.size, room = proc_listpids(UInt32(kind), UInt32(id), nil, 0)
        guard room > 0 else { return [] }
        var found = [pid_t](repeating: 0, count: Int(room) / size)
        let used = proc_listpids(UInt32(kind), UInt32(id), &found, room)
        return found.prefix(max(0, Int(used)) / size).filter { $0 > 0 }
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
    #endif
}

#if os(macOS)
/// A child process read line by line with timeouts (provider CLIs, `codex app-server`, the MCP server in tests).
@_spi(Internal) public final class LineProc: @unchecked Sendable {  // unchecked: queue, errText and asked are guarded by cond; p and the pipes are let
    @_spi(Internal) public enum Next: Sendable { case line(String), eof, timeout }
    private let p: Process
    private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    private let cond = NSCondition()                           // thread-bound: next(timeout:) blocks its caller until a line arrives
    private var queue: [String?] = []
    private var errText = ""
    private var asked: [Int32] = []                            // the processes that `terminate` asked to end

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
            var lines = LineCutter()
            while true {
                let d = out.availableData
                if d.isEmpty { break }
                for line in lines.add(d) { self?.push(line) }
            }
            if !lines.rest.isEmpty { self?.push(lines.rest) }
            self?.push(nil)
            try? out.close()
        }
        Thread.detachNewThread { [weak self] in
            while true {
                let d = err.availableData
                if d.isEmpty { break }
                guard let me = self else { continue }          // read on, or what the program left would end at its next line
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

    /// How many lines have arrived that `next` has not returned.
    @_spi(Internal) public var waiting: Int { cond.withLock { queue.count { $0 != nil } } }

    @_spi(Internal) public func write(_ text: String) { try? inPipe.fileHandleForWriting.write(contentsOf: Data(text.utf8)) }

    @_spi(Internal) public func closeInput() { try? inPipe.fileHandleForWriting.close() }

    @_spi(Internal) public var isRunning: Bool { p.isRunning }

    /// SIGTERM to the process and everything that it started (`Sh.killTree`), also when the process itself has ended.
    @_spi(Internal) public func terminate() {
        let all = Sh.killTree(pid, SIGTERM, ended: !p.isRunning)
        cond.withLock { asked += all }
    }

    /// Wait for exit; kill the process and what it started after `timeout`. Returns the exit code (-9 when killed). What `terminate`
    /// asked to end gets a second more than the process: a tool that does not listen would work on after its CLI has ended.
    @_spi(Internal) public func wait(timeout: Double) -> Int32 {
        let end = Date().addingTimeInterval(timeout)
        while p.isRunning, Date() < end { usleep(50_000) }
        let late = p.isRunning
        if late {
            Sh.killTree(pid)
            p.waitUntilExit()
        }
        let ending = cond.withLock { defer { asked = [] }; return asked }, grace = Date().addingTimeInterval(1)
        // A program that started while the others were asked to end is in the group.
        func left() -> [Int32] { ending.isEmpty ? [] : (ending + Sh.orphans(of: pid)).filter { $0 != pid && kill($0, 0) == 0 } }
        while !left().isEmpty, Date() < grace { usleep(20_000) }
        for other in left() { Sh.killTree(other) }
        return late ? -9 : p.terminationReason == .uncaughtSignal ? -p.terminationStatus : p.terminationStatus
    }
}
#endif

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

#if os(macOS)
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
#endif
