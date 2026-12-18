import Foundation

/// The MCP wire revisions this package knows, in order.
///
/// The revision was a string literal in two places (`MCPServer`'s default argument and a comment in the envelope
/// types). A literal cannot say which features it implies, so a transport could not ask "does this revision have
/// Streamable HTTP?" without hardcoding the answer beside it. One type answers both questions.
public enum MCPProtocolRevision: String, Sendable, Equatable, CaseIterable, Comparable {
    /// The revision the stdio server has always advertised.
    case v2024_11_05 = "2024-11-05"
    /// The revision that introduced Streamable HTTP, which `SwiftMCPHTTPServer` implements.
    case v2025_03_26 = "2025-03-26"

    /// Whether a client speaking this revision can use the Streamable HTTP transport.
    public var supportsStreamableHTTP: Bool { self >= .v2025_03_26 }

    /// What a server advertises when nothing else is configured: the oldest revision, so an existing client keeps
    /// working. A transport that needs more says so itself.
    public static let `default`: MCPProtocolRevision = .v2024_11_05

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (Self.allCases.firstIndex(of: lhs) ?? 0) < (Self.allCases.firstIndex(of: rhs) ?? 0)
    }
}
