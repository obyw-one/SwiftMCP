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
    /// The raw device-signed credential, as `DeviceSignatureHeader.parse` reads it.
    public let deviceSignature: String?
    /// The JSON-RPC message, when one has arrived. `initialize` is named in here and nowhere else.
    public let body: Data?

    /// Whether the body names `initialize`. DECODED, so a tool whose arguments mention the word cannot open a
    /// session.
    public var isInitializeByBody: Bool { JSONRPCEnvelope.decode(body)?.method == "initialize" }

    /// Whether the message is a notification: a method with no `id` gets no answer, per JSON-RPC.
    public var isNotificationByBody: Bool { JSONRPCEnvelope.decode(body)?.isNotification ?? false }

    public init(method: String, origin: String? = nil, accept: String? = nil, sessionID: String? = nil, lastEventID: String? = nil, revision: String? = nil, deviceSignature: String? = nil, body: Data? = nil) {
        self.method = method
        self.origin = origin
        self.accept = accept
        self.sessionID = sessionID
        self.lastEventID = lastEventID
        self.revision = revision
        self.deviceSignature = deviceSignature
        self.body = body
    }
}

/// The request flow of MCP Streamable HTTP, as a decision over headers.
public struct StreamableRouter: Sendable {
    public let policy: StreamableHTTPPolicy
    /// Whether this request is the `initialize` call, which is the one POST allowed without a session.
    ///
    /// The default answered `false` for every request, which made `initialize` impossible to serve: the one call
    /// that may arrive without a session was refused for not having one. `initialize` is named in the BODY, so
    /// the default now reads it from there and the closure stays for a caller that knows better.
    public let isInitialize: @Sendable (StreamableRequestHead) -> Bool

    public init(policy: StreamableHTTPPolicy, isInitialize: @escaping @Sendable (StreamableRequestHead) -> Bool = { $0.isInitializeByBody }) {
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
    ///
    /// `unauthorised` is 401 and `capabilityNotGranted` is 403, and the split is the useful part: 401 says the
    /// caller proved nothing, so authenticating would help, while 403 says the caller is known and merely
    /// lacks the scope, so re-authenticating with the same token would change nothing. Collapsing both to 403
    /// would send a client round a retry loop that cannot succeed.
    public static func status(for refusal: StreamableRefusal) -> Int {
        switch refusal {
        case .foreignOrigin: return 403
        case .unauthorised: return 401
        case .capabilityNotGranted: return 403
        case .sessionRequired, .unknownSession, .sessionEvicted: return 404
        case .revisionTooOld, .revisionUnsupported: return 426
        case .plainBindNotLoopback: return 500
        case .bodyTooLarge: return 413
        }
    }

    public static func reason(for refusal: StreamableRefusal) -> String {
        switch refusal {
        case .foreignOrigin(let origin): return "origin \(origin) is not allowed"
        case .unauthorised(let reason): return reason
        case .capabilityNotGranted(let tool, let required, let granted):
            let held = granted.map(\.rawValue).sorted().joined(separator: ", ")
            return "\(tool) needs \(required.rawValue) and this token carries \(held.isEmpty ? "nothing" : held)"
        case .sessionRequired: return "Mcp-Session-Id is required after initialize"
        case .unknownSession(let id): return "unknown session \(id)"
        case .sessionEvicted(let id, let why): return "session \(id) was evicted: \(why.rawValue)"
        case .revisionTooOld(let revision): return "revision \(revision) has no Streamable HTTP"
        case .revisionUnsupported(let revision, let supported):
            return "revision \(revision) is not implemented by this server; it serves \(supported.joined(separator: ", "))"
        case .plainBindNotLoopback(let host): return "plain HTTP may not bind \(host)"
        case .bodyTooLarge(let limit): return "request body exceeds \(limit) bytes"
        }
    }
}

/// The NIOHTTP1 channel handler: it reads a head, asks the router, and renders the answer. Every rule it applies
/// lives in `StreamableRouter` and the policies, so this type stays small enough to read in one sitting.
public final class StreamableHTTPHandler: ChannelInboundHandler {
    public typealias InboundIn = HTTPServerRequestPart
    public typealias OutboundOut = HTTPServerResponsePart

    private let router: StreamableRouter
    private let messages: (any MCPMessageHandling)?
    private let sessions: SessionTable
    private let replay: ReplayLog
    private let sessionHeader = "mcp-session-id"
    private let lastEventHeader = "last-event-id"
    private let revisionHeader = "mcp-protocol-version"

    private var request: HTTPRequestHead?
    private var body = Data()
    private var overflowed = false

    public init(
        router: StreamableRouter,
        messages: (any MCPMessageHandling)? = nil,
        sessions: SessionTable,
        replay: ReplayLog
    ) {
        self.router = router
        self.messages = messages
        self.sessions = sessions
        self.replay = replay
    }

    public func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            request = head
            body = Data()
            overflowed = false
        case .body(var buffer):
            // WHY: stop at the ceiling instead of buffering to find out how far past it went.
            guard !overflowed else { return }
            if body.count + buffer.readableBytes > router.policy.maxBodyBytes {
                overflowed = true
                body = Data()
                return
            }
            if let bytes = buffer.readBytes(length: buffer.readableBytes) { body.append(contentsOf: bytes) }
        case .end:
            guard let head = request else { return }
            serve(context: context, request: head, body: overflowed ? nil : body, overflowed: overflowed)
            request = nil
            body = Data()
            overflowed = false
        }
    }

    /// One request, answered. The decision stays in `StreamableRouter`; this renders it and, when the router says
    /// the request is served, runs the message through the server and writes what it answered.
    private func serve(context: ChannelHandlerContext, request: HTTPRequestHead, body: Data?, overflowed: Bool) {
        if overflowed {
            let refusal = StreamableRefusal.bodyTooLarge(limit: router.policy.maxBodyBytes)
            write(context: context, status: HTTPResponseStatus(statusCode: StreamableRouter.status(for: refusal)),
                  contentType: "text/plain", body: StreamableRouter.reason(for: refusal))
            return
        }

        let head = StreamableRequestHead(
            method: request.method.rawValue,
            origin: request.headers.first(name: "origin"),
            accept: request.headers.first(name: "accept"),
            sessionID: request.headers.first(name: sessionHeader),
            lastEventID: request.headers.first(name: lastEventHeader),
            revision: request.headers.first(name: revisionHeader),
            body: body)

        let action = router.action(for: head)
        let loop = context.eventLoop
        let box = NIOLoopBound(context, eventLoop: loop)

        switch action {
        case .refuse(let status, let reason):
            write(context: context, status: HTTPResponseStatus(statusCode: status), contentType: "text/plain", body: reason)

        case .respondJSON:
            let opening = head.isInitializeByBody
            let message = body.flatMap { String(bytes: $0, encoding: .utf8) }
            let sessions = sessions
            let messages = messages
            let revision = router.policy.revision
            let isNotification = head.isNotificationByBody
            let presented = head.sessionID
            promiseTask(loop: loop) {
                await Self.served(
                    Asked(message: message, opening: opening, isNotification: isNotification, presented: presented),
                    sessions: sessions, messages: messages, revision: revision)
            }.whenComplete { result in
                self.render(result, into: box.value)
            }

        case .openStream(_, let replayFrom):
            let message = body.flatMap { String(bytes: $0, encoding: .utf8) }
            let messages = messages
            let replay = replay
            let presentedForStream = head.sessionID
            let sessionsForStream = sessions
            promiseTask(loop: loop) { () -> [ReplayableEvent] in
                // WHY: a stream is a served request like any other; an unknown session may not open one.
                guard let session = try? await sessionsForStream.touch(presentedForStream.map(SessionID.init(value:))) else {
                    return []
                }
                if let replayFrom, let held = await replay.events(for: session, after: replayFrom), !held.isEmpty {
                    return held
                }
                guard let answer = await Self.answer(message, through: messages) else { return [] }
                return [await replay.append(Data(answer.utf8), to: session)]
            }.whenComplete { result in
                let context = box.value
                switch result {
                case .success(let events):
                    self.writeStream(context: context, events: events)
                case .failure(let error):
                    self.write(context: context, status: .internalServerError, contentType: "text/plain", body: "\(error)")
                }
            }
        }
    }

    /// What one served request produced. A named type rather than a tuple: four positional values is where a
    /// caller starts reading the wrong one.
    private struct Served: Sendable {
        var issued: SessionID?
        var answer: String?
        var isNotification: Bool
        var refusal: StreamableRefusal?
    }

    /// Opens or validates the session, then runs the message through the server.
    /// What the request asked for, as one value: seven parameters is where a call site starts passing the right
    /// things in the wrong order.
    private struct Asked: Sendable {
        let message: String?
        let opening: Bool
        let isNotification: Bool
        let presented: String?
    }

    private static func served(
        _ asked: Asked,
        sessions: SessionTable,
        messages: (any MCPMessageHandling)?,
        revision: MCPProtocolRevision
    ) async -> Served {
        let (message, opening, isNotification, presented) = (asked.message, asked.opening, asked.isNotification, asked.presented)
        var issued: SessionID?
        if opening {
            issued = await sessions.open(revision: revision)
        } else {
            // WHY: an id the table never issued, or one it evicted, must not be served.
            do {
                _ = try await sessions.touch(presented.map(SessionID.init(value:)))
            } catch let refusal as StreamableRefusal {
                return Served(issued: nil, answer: nil, isNotification: false, refusal: refusal)
            } catch {
                return Served(issued: nil, answer: nil, isNotification: false, refusal: .sessionRequired)
            }
        }
        let answer = await Self.answer(message, through: messages)
        return Served(issued: issued, answer: answer, isNotification: isNotification, refusal: nil)
    }

    private func render(_ result: Result<Served, Error>, into context: ChannelHandlerContext) {
        switch result {
        case .success(let served):
            if let refusal = served.refusal {
                write(context: context,
                      status: HTTPResponseStatus(statusCode: StreamableRouter.status(for: refusal)),
                      contentType: "text/plain", body: StreamableRouter.reason(for: refusal))
                return
            }
            // WHY: JSON-RPC answers nothing to a notification, so the status carries the acceptance.
            guard let answer = served.answer, !served.isNotification else {
                write(context: context, status: .accepted, contentType: "text/plain", body: "", session: served.issued)
                return
            }
            write(context: context, status: .ok, contentType: "application/json", body: answer, session: served.issued)
        case .failure(let error):
            write(context: context, status: .internalServerError, contentType: "text/plain", body: "\(error)")
        }
    }

    /// Runs one message through the server, or answers a JSON-RPC parse error when the body is not JSON at all.
    private static func answer(_ message: String?, through messages: (any MCPMessageHandling)?) async -> String? {
        guard let message else { return nil }
        guard JSONRPCEnvelope.isWellFormed(Data(message.utf8)) else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}"#
        }
        guard let messages else { return nil }
        return await messages.handleMessage(message)
    }

    private func promiseTask<T: Sendable>(loop: EventLoop, _ body: @escaping @Sendable () async -> T) -> EventLoopFuture<T> {
        let promise = loop.makePromise(of: T.self)
        Task { promise.succeed(await body()) }
        return promise.futureResult
    }

    private func write(
        context: ChannelHandlerContext,
        status: HTTPResponseStatus,
        contentType: String,
        body: String,
        session: SessionID? = nil
    ) {
        var headers = HTTPHeaders()
        headers.add(name: "content-type", value: contentType)
        headers.add(name: "content-length", value: String(body.utf8.count))
        if let session { headers.add(name: sessionHeader, value: session.value) }
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers))), promise: nil)
        var buffer = context.channel.allocator.buffer(capacity: body.utf8.count)
        buffer.writeString(body)
        context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    /// Writes the events as SSE frames, each with its id, so a client that drops can resume with Last-Event-ID.
    private func writeStream(context: ChannelHandlerContext, events: [ReplayableEvent]) {
        var text = ""
        for event in events {
            text += "id: \(event.id)\n"
            text += "event: message\n"
            text += "data: \(String(bytes: event.payload, encoding: .utf8) ?? "")\n\n"
        }
        write(context: context, status: .ok, contentType: "text/event-stream", body: text)
    }
}
#endif
