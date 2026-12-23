// Secret masking for anything written to an audit log, a notification or a knowledge index. `standard` is the studio's
// rule set (DB.secretKey / DB.secretVal / DB.redact forward to it).
import Foundation

/// Masks credential-shaped text and values stored under sensitive keys.
public struct Redactor: Sendable {
    /// Key names whose string values are always masked.
    public let keys: Rx
    /// Values that look like a credential wherever they appear.
    public let values: Rx

    /// Configures the key and value patterns used for masking.
    public init(keys: Rx, values: Rx) {
        self.keys = keys
        self.values = values
    }

    /// Default patterns for common secret keys, bearer tokens and private keys. A private key is masked up to its last line or, when
    /// the text ends or breaks off before that, as far as it looks like a key.
    public static let standard = Redactor(
        keys: Rx("(token|secret|password|passwd|api[_-]?key|authorization|private[_-]?key|code$)", ci: true),
        values: Rx("(-----BEGIN [A-Z ]*PRIVATE KEY-----(?:(?:(?!-----BEGIN)[\\s\\S])*?-----END [A-Z ]*PRIVATE KEY-----|[\\w+/=:,\\s\\\\-]*)"
            + "|\\bsk-[A-Za-z0-9_-]{16,}|\\bgh[pousr]_[A-Za-z0-9]{20,}|\\bgithub_pat_\\w{20,}|\\bAIza[\\w-]{35}|\\bAKIA[0-9A-Z]{16}\\b"
            + "|\\bxox[baprs]-[A-Za-z0-9-]{10,}|\\b\\d{8,10}:[A-Za-z0-9_-]{30,}\\b|Bearer\\s+[A-Za-z0-9._~+/-]{16,}=*)"))

    /// Recursively masks matching values in a JSON tree.
    public func redact(_ v: JSON, key: String = "") -> JSON {
        switch v {
        case .object(let o): return .object(Dictionary(uniqueKeysWithValues: o.map { ($0.key, redact($0.value, key: $0.key)) }))
        case .array(let a): return .array(a.map { redact($0, key: key) })
        case .string(let s): return .string(!key.isEmpty && keys.test(key) ? "<redacted>" : values.sub(s, "<redacted>"))
        default: return v
        }
    }

    /// Replaces credential-shaped substrings with a redaction marker.
    public func redact(_ s: String) -> String { values.sub(s, "<redacted>") }

    /// Whether the text contains a value matching the credential pattern.
    public func looksSecret(_ s: String) -> Bool { values.test(s) }
}
