#if os(macOS) || os(Linux)
import Foundation
import NIOCore
import NIOHTTP1
import SwiftMCPCore

/// What the handler decided to do with one request, before any body is written. Returning this from a pure
/// function is what lets the decision be tested without a socket; the channel code below only renders it.
public enum StreamableAction: Sendable, Equatable {
    case refuse(status: Int, reason: String)
    case respondJSON(session: String?)
    case openStream(session: String?, replayFrom: Int?)
}

/// The headers the transport reads. Named rather than passed as a dictionary so a missing one is a compile error
/// instead of a silent nil.
public struct StreamableRequestHead: Sendable, Equatable {
    public let method: String
    public let origin: String?
    public let accept: String?
    public let sessionID: String?
    public let lastEventID: String?
    public let revision: String?

    public init(method: String, origin: String? = nil, accept: String? = nil, sessionID: String? = nil, lastEventID: String? = nil, revision: String? = nil) {
        self.method = method
        self.origin = origin
        self.accept = accept
        self.sessionID = sessionID
        self.lastEventID = lastEventID
        self.revision = revision
    }
}

/// The request flow of MCP Streamable HTTP, as a decision over headers.
public struct StreamableRouter: Sendable {
    public let policy: StreamableHTTPPolicy
    /// Whether this request is the `initialize` call, which is the one POST allowed without a session.
    public let isInitialize: @Sendable (StreamableRequestHead) -> Bool

    public init(policy: StreamableHTTPPolicy, isInitialize: @escaping @Sendable (StreamableRequestHead) -> Bool = { _ in false }) {
        self.policy = policy
        self.isInitialize = isInitialize
    }

    public func action(for head: StreamableRequestHead) -> StreamableAction {
        do {
            try policy.origins.check(origin: head.origin)
            try policy.checkRevision(head.revision)
        } catch let refusal as StreamableRefusal {
            return .refuse(status: Self.status(for: refusal), reason: Self.reason(for: refusal))
        } catch {
            return .refuse(status: 400, reason: "\(error)")
        }

        if head.sessionID == nil, !isInitialize(head) {
            return .refuse(status: Self.status(for: .sessionRequired), reason: Self.reason(for: .sessionRequired))
        }
        switch policy.responseKind(accept: head.accept) {
        case .json:
            return .respondJSON(session: head.sessionID)
        case .eventStream:
            return .openStream(session: head.sessionID, replayFrom: policy.lastEventID(from: head.lastEventID))
        }
    }

    /// A refusal maps to one status, in one place, so the transport cannot answer 200 with an error inside.
    public static func status(for refusal: StreamableRefusal) -> Int {
        switch refusal {
        case .foreignOrigin: return 403
        case .sessionRequired, .unknownSession, .sessionEvicted: return 404
        case .revisionTooOld, .revisionUnsupported: return 426
        case .plainBindNotLoopback: return 500
        }
    }

    public static func reason(for refusal: StreamableRefusal) -> String {
        switch refusal {
        case .foreignOrigin(let origin): return "origin \(origin) is not allowed"
        case .sessionRequired: return "Mcp-Session-Id is required after initialize"
        case .unknownSession(let id): return "unknown session \(id)"
        case .sessionEvicted(let id, let why): return "session \(id) was evicted: \(why.rawValue)"
        case .revisionTooOld(let revision): return "revision \(revision) has no Streamable HTTP"
        case .revisionUnsupported(let revision, let supported):
            return "revision \(revision) is not implemented by this server; it serves \(supported.joined(separator: ", "))"
        case .plainBindNotLoopback(let host): return "plain HTTP may not bind \(host)"
        }
    }
}

/// The NIOHTTP1 channel handler: it reads a head, asks the router, and renders the answer. Every rule it applies
/// lives in `StreamableRouter` and the policies, so this type stays small enough to read in one sitting.
public final class StreamableHTTPHandler: ChannelInboundHandler {
    public typealias InboundIn = HTTPServerRequestPart
    public typealias OutboundOut = HTTPServerResponsePart

    private let router: StreamableRouter
    private let sessionHeader = "mcp-session-id"
    private let lastEventHeader = "last-event-id"
    private let revisionHeader = "mcp-protocol-version"

    public init(router: StreamableRouter) { self.router = router }

    public func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .head(let request) = unwrapInboundIn(data) else { return }
        let head = StreamableRequestHead(
            method: request.method.rawValue,
            origin: request.headers.first(name: "origin"),
            accept: request.headers.first(name: "accept"),
            sessionID: request.headers.first(name: sessionHeader),
            lastEventID: request.headers.first(name: lastEventHeader),
            revision: request.headers.first(name: revisionHeader))

        switch router.action(for: head) {
        case .refuse(let status, let reason):
            write(context: context, status: HTTPResponseStatus(statusCode: status), contentType: "text/plain", body: reason)
        case .respondJSON:
            write(context: context, status: .ok, contentType: "application/json", body: "{}")
        case .openStream:
            write(context: context, status: .ok, contentType: "text/event-stream", body: "")
        }
    }

    private func write(context: ChannelHandlerContext, status: HTTPResponseStatus, contentType: String, body: String) {
        var headers = HTTPHeaders()
        headers.add(name: "content-type", value: contentType)
        headers.add(name: "content-length", value: String(body.utf8.count))
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers))), promise: nil)
        var buffer = context.channel.allocator.buffer(capacity: body.utf8.count)
        buffer.writeString(body)
        context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }
}
#endif
