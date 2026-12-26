// What a Claude model takes, by its name: the Messages API answers a parameter that a model does not know with a 400.
import Foundation
@_spi(Internal) import SwilChainCore

/// Family and version from a name such as "claude-opus-5-6" or "us.anthropic.claude-sonnet-4-5-20250929-v1:0". There is none for the models of others, nor
/// for Claude 3, whose names end with the family: they get every parameter.
struct ClaudeModel {
    let family: String
    let version: (Int, Int)

    init?(_ name: String) {
        guard let m = Rx(#"claude-([a-z]+)-(\d{1,2})(?:-(\d{1,2}))?(?!\d)"#).first(name), let major = Int(m[2]) else { return nil }
        family = m[1]
        version = (major, Int(m[3]) ?? 0)
    }

    /// Whether a temperature is taken. The later models sample as they are.
    var takesTemperature: Bool { version < (family == "opus" ? (4, 7) : (5, 0)) }

    /// Whether the model refuses to be made to call a tool. It can only be asked to.
    var choosesItsTools: Bool {
        switch family {
        case "haiku": false
        case "fable", "mythos": version >= (5, 1)
        default: version >= (5, 5)
        }
    }

    /// The limit for an answer that names none. It is only a limit: tokens that are not written cost nothing.
    var usualLimit: Int { version >= (4, 5) ? 64_000 : HTTPLLM.anthropicMaxTokens }
}
