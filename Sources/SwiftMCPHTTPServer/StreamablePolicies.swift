import Foundation
import SwiftMCPCore

/// Which `Origin` headers the server accepts.
///
/// A local MCP server is reachable from any page the user's browser happens to load, so an absent allowlist is a
/// cross-site invitation. The default refuses every origin: a browser client must be allowed on purpose.
public struct OriginPolicy: Sendable, Equatable {
    public let allowed: Set<String>

    public init(allowed: Set<String> = []) { self.allowed = Set(allowed.map { $0.lowercased() }) }

    /// A request with no `Origin` is not a browser request and is allowed; a foreign one is refused by name.
    public func check(origin: String?) throws(StreamableRefusal) {
        guard let origin, !origin.isEmpty else { return }
        guard allowed.contains(origin.lowercased()) else { throw .foreignOrigin(origin) }
    }
}

/// Where the server may listen, and on what.
///
/// Binding a plain HTTP MCP server to a routable address publishes every tool the host exposes. The default is
/// loopback, and anything else has to carry TLS.
public struct BindPolicy: Sendable, Equatable {
    public static let loopbackHosts: Set<String> = ["127.0.0.1", "::1", "localhost"]

    public let host: String
    public let port: Int
    public let usesTLS: Bool

    public init(host: String = "127.0.0.1", port: Int = 0, usesTLS: Bool = false) {
        self.host = host
        self.port = port
        self.usesTLS = usesTLS
    }

    public var isLoopback: Bool { Self.loopbackHosts.contains(host.lowercased()) }

    public func validate() throws(StreamableRefusal) {
        guard isLoopback || usesTLS else { throw .plainBindNotLoopback(host) }
    }
}

/// What a POST should be answered with.
public enum ResponseKind: String, Sendable, Equatable {
    /// One JSON body: the client did not ask for a stream.
    case json
    /// An SSE stream: the client accepts `text/event-stream`.
    case eventStream
}

/// The request-shaping decisions, kept out of the channel handler so they can be tested without a socket.
public struct StreamableHTTPPolicy: Sendable {
    public let origins: OriginPolicy
    public let bind: BindPolicy
    public let revision: MCPProtocolRevision

    public init(origins: OriginPolicy = OriginPolicy(), bind: BindPolicy = BindPolicy(), revision: MCPProtocolRevision = .v2025_03_26) {
        self.origins = origins
        self.bind = bind
        self.revision = revision
    }

    /// SSE when the client accepts it, JSON otherwise. An `Accept` naming both is answered with a stream, because
    /// the server may have more than one message to send and a stream can carry one.
    public func responseKind(accept: String?) -> ResponseKind {
        (accept ?? "").lowercased().contains("text/event-stream") ? .eventStream : .json
    }

    /// The revision the client asked for must support this transport.
    public func checkRevision(_ requested: String?) throws(StreamableRefusal) {
        guard let requested, !requested.isEmpty else { return }
        guard let parsed = MCPProtocolRevision(rawValue: requested), parsed.supportsStreamableHTTP else {
            throw .revisionTooOld(requested)
        }
    }

    /// `Last-Event-ID` as an integer, ignoring a header that is not one.
    public func lastEventID(from header: String?) -> Int? {
        guard let header, let value = Int(header.trimmingCharacters(in: .whitespaces)) else { return nil }
        return value
    }
}
