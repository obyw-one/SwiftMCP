import Foundation

// MARK: - MCPToolCapability

/// What a caller must be allowed to do before a tool will run for it.
///
/// Two cases, because the distinction a token is scoped on is "does this change anything": a client granted
/// read access may list specs and search memory, and must not be able to dispatch a wave with the same token.
public enum MCPToolCapability: String, Sendable, Equatable, Codable, CaseIterable {
    /// Answers a question and changes nothing.
    case read
    /// Changes state, spends budget, or causes an effect outside the server.
    case write
}

extension MCPToolCapability {
    /// The capability a tool is assumed to need when it does not say.
    ///
    /// `.write`, deliberately, and this is the security property of the whole wave. A default of `.read` would
    /// mean every tool added later is callable by a read-scoped token until somebody remembers to annotate it —
    /// so the failure would be silent, in the direction of granting access, and discoverable only by audit.
    /// Defaulting to `.write` makes the same forgetfulness fail closed: the tool refuses a read token until its
    /// author states that reading is all it does.
    public static let unannotated: MCPToolCapability = .write
}
