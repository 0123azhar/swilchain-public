// The macOS sandbox for agent commands (sandbox-exec): writes only inside the root folder (never its `.git`) and build caches, no reads of
// credentials or of the host's own data, no network unless the policy allows it.
@_exported @_spi(Internal) import SwilChainCore
import Foundation

#if os(macOS)  // the sandbox runs programs, and iOS lets no app start one
/// What the sandbox allows, read by `Sandbox` on every command (owner edits take effect at once).
public struct SandboxPolicy: Sendable {
    /// Off: commands run unsandboxed.
    public var enabled = true
    /// Outbound network beyond localhost.
    public var network = false
    /// Extra writable folders (`~` is expanded).
    public var writeDirs: [String] = []
    /// Extra unreadable folders, after the standard credential folders (the host's own data).
    public var readDenied: [String] = []

    /// Configures network, filesystem and activation rules for spawned shells.
    public init(enabled: Bool = true, network: Bool = false, writeDirs: [String] = [], readDenied: [String] = []) {
        self.enabled = enabled
        self.network = network
        self.writeDirs = writeDirs
        self.readDenied = readDenied
    }
}

/// Builds macOS sandbox profiles and command arguments for a workspace.
public final class Sandbox: Sendable {
    @_spi(Internal) public static let exe = "/usr/bin/sandbox-exec"
    let policy: @Sendable () -> SandboxPolicy

    /// Reads the supplied policy when preparing each command.
    public init(policy: @escaping @Sendable () -> SandboxPolicy = { SandboxPolicy() }) { self.policy = policy }

    /// Whether the policy enables sandboxing and the sandbox executable exists.
    public var available: Bool { available(policy()) }
    func available(_ p: SandboxPolicy) -> Bool { Files.executable(Self.exe) && p.enabled }

    static func quote(_ p: String) -> String { "\"" + p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    /// The kernel's name for a path (/var/… is /private/var/…); the sandbox matches only that.
    @_spi(Internal) public static func real(_ path: String) -> String {
        var p = path, rest: [String] = []
        while p != "/", !p.isEmpty {                                       // the deepest existing ancestor decides
            if let r = realpath(p, nil) { defer { free(r) }; return ([String(cString: r)] + rest.reversed()).joined(separator: "/") }
            rest.append((p as NSString).lastPathComponent); p = (p as NSString).deletingLastPathComponent
        }
        return path
    }

    /// Returns the sandbox profile for a workspace, optionally overriding network access.
    public func profile(root: String, network: Bool? = nil) -> String { profile(root: root, network: network, policy()) }

    func profile(root: String, network: Bool?, _ policy: SandboxPolicy) -> String {
        let home = NSHomeDirectory()
        func sub(_ ps: [String]) -> String { ps.map { "(subpath \(Self.quote(Self.real($0))))" }.joined(separator: " ") }
        let writable = ["/private/tmp", "/private/var/folders", "/dev"]
            + ["Library/Caches", "Library/Developer", "Library/org.swift.swiftpm", ".swiftpm", ".cache", ".npm"].map { Files.join(home, $0) }
            + policy.writeDirs.map { ($0 as NSString).expandingTildeInPath }
        let secret = [".ssh", ".aws", ".gnupg", ".netrc", ".config/gh", ".docker", ".kube", "Library/Keychains", "Library/Cookies"].map { Files.join(home, $0) }
            + policy.readDenied
        var p = "(version 1)\n(allow default)\n(deny file-write*)\n(allow file-write* \(sub(writable)))\n(deny file-read* \(sub(secret)))\n"
            + "(allow file-read* file-write* \(sub([root])))\n(deny file-write* \(sub([Files.join(root, ".git")])))\n"
        if !(network ?? policy.network) {
            p += "(deny network-outbound (remote ip \"*:*\"))\n(allow network-outbound (remote ip \"localhost:*\"))\n"
        }
        return p
    }

    /// The command line that runs `script` in a shell, sandboxed when the sandbox is available.
    public func shell(_ script: String, root: String) -> [String] {
        let sh = ["/bin/zsh", "-c", script], p = policy()
        return available(p) ? [Self.exe, "-p", profile(root: root, network: nil, p)] + sh : sh
    }
}
#endif
