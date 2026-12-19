#if os(macOS) || os(Linux)
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix

// MARK: - Configuration

/// What one probe run emits, and where it binds.
public struct ProbeServerConfiguration: Sendable, Equatable {
    /// How many SSE events a stream request emits before the server ends the response.
    public let eventCount: Int
    /// The wall-clock distance between two consecutive events. The spec's probe uses 200 ms:
    /// long enough that a buffering client cannot hide behind scheduling noise.
    public let spacing: Duration
    /// The interface to bind. Loopback by default — a probe never needs a reachable port.
    public let host: String
    /// The port to bind; 0 asks the kernel for a free one, which `start()` reports back in its URL.
    public let port: Int

    public init(
        eventCount: Int = 8,
        spacing: Duration = .milliseconds(200),
        host: String = "127.0.0.1",
        port: Int = 0
    ) {
        self.eventCount = eventCount
        self.spacing = spacing
        self.host = host
        self.port = port
    }
}

/// One event leaving the server: its index, and how long after the run's origin its write was flushed.
public struct ProbeEmission: Sendable, Equatable {
    public let index: Int
    public let sentAfter: Duration

    public init(index: Int, sentAfter: Duration) {
        self.index = index
        self.sentAfter = sentAfter
    }
}

/// Why a probe server could not serve.
public enum ProbeServerError: Error, Equatable {
    case noPortAssigned
    case urlNotComposable
}

// MARK: - ProbeServer

/// A SwiftNIO HTTP/1.1 server that answers `GET /probe/stream` with a chunked `text/event-stream`
/// response of `configuration.eventCount` events, each flushed `configuration.spacing` after the
/// one before it, and records the instant each event's write completed.
///
/// Those recorded emissions are the SEND side of the measurement; a candidate client's arrivals are
/// the other side, and `StreamClassifier` compares the two. The deadlines are computed once, from
/// the instant the request ended, so a slow write cannot drift the schedule of the events after it.
public final class ProbeServer: Sendable {
    /// The one route the probe serves.
    public static let streamPath = "/probe/stream"

    public let configuration: ProbeServerConfiguration
    public let timeline: ProbeTimeline

    private let emissionBox = NIOLockedValueBox<[ProbeEmission]>([])
    private let channelBox = NIOLockedValueBox<(any Channel)?>(nil)

    public init(configuration: ProbeServerConfiguration = ProbeServerConfiguration(), timeline: ProbeTimeline = ProbeTimeline()) {
        self.configuration = configuration
        self.timeline = timeline
    }

    /// Every event this server has flushed so far, in flush order.
    public var emissions: [ProbeEmission] {
        emissionBox.withLockedValue { $0 }
    }

    /// Binds and returns the stream URL, port included.
    @discardableResult
    public func start() async throws -> URL {
        let configuration = configuration
        let timeline = timeline
        let emissionBox = emissionBox
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.backlog, value: 16)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline().flatMapThrowing {
                    try channel.pipeline.syncOperations.addHandler(
                        ProbeStreamHandler(configuration: configuration, timeline: timeline) { emission in
                            emissionBox.withLockedValue { $0.append(emission) }
                        })
                }
            }
            .bind(host: configuration.host, port: configuration.port)
            .get()
        channelBox.withLockedValue { $0 = channel }
        guard let port = channel.localAddress?.port else { throw ProbeServerError.noPortAssigned }
        var components = URLComponents()
        components.scheme = "http"
        components.host = configuration.host
        components.port = port
        components.path = Self.streamPath
        guard let url = components.url else { throw ProbeServerError.urlNotComposable }
        return url
    }

    /// Closes the listening socket. A stream already in flight ends itself after its last event.
    public func stop() async throws {
        let channel = channelBox.withLockedValue { value -> (any Channel)? in
            let channel = value
            value = nil
            return channel
        }
        try await channel?.close().get()
    }
}

// MARK: - ProbeStreamHandler

/// Answers one connection: a head, then `eventCount` SSE events on their deadlines, then the
/// terminating chunk and a close. Confined to its channel's event loop.
private final class ProbeStreamHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let configuration: ProbeServerConfiguration
    private let timeline: ProbeTimeline
    private let record: @Sendable (ProbeEmission) -> Void
    private var isStreamRequest = false

    init(
        configuration: ProbeServerConfiguration,
        timeline: ProbeTimeline,
        record: @escaping @Sendable (ProbeEmission) -> Void
    ) {
        self.configuration = configuration
        self.timeline = timeline
        self.record = record
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            isStreamRequest = head.uri.hasPrefix(ProbeServer.streamPath)
        case .body:
            break
        case .end:
            if isStreamRequest {
                stream(on: context.channel)
            } else {
                refuse(on: context.channel)
            }
        }
    }

    private func stream(on channel: any Channel) {
        var headers = HTTPHeaders()
        headers.add(name: "content-type", value: "text/event-stream")
        headers.add(name: "cache-control", value: "no-cache")
        headers.add(name: "transfer-encoding", value: "chunked")
        channel.writeAndFlush(HTTPServerResponsePart.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers)), promise: nil)

        guard configuration.eventCount > 0 else {
            channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
            return
        }

        let start = NIODeadline.now()
        let timeline = timeline
        let record = record
        let lastIndex = configuration.eventCount - 1
        for index in 0..<configuration.eventCount {
            channel.eventLoop.scheduleTask(deadline: start + Self.amount(configuration.spacing * index)) {
                guard channel.isActive else { return }
                var buffer = channel.allocator.buffer(capacity: 48)
                buffer.writeString("id: \(index)\ndata: probe-event-\(index)\n\n")
                let flushed = channel.eventLoop.makePromise(of: Void.self)
                channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: flushed)
                flushed.futureResult.whenSuccess {
                    record(ProbeEmission(index: index, sentAfter: timeline.elapsed()))
                    guard index == lastIndex else { return }
                    channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in
                        channel.close(promise: nil)
                    }
                }
            }
        }
    }

    private func refuse(on channel: any Channel) {
        var headers = HTTPHeaders()
        headers.add(name: "content-length", value: "0")
        channel.writeAndFlush(HTTPServerResponsePart.head(HTTPResponseHead(version: .http1_1, status: .notFound, headers: headers)), promise: nil)
        channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
    }

    private static func amount(_ duration: Duration) -> TimeAmount {
        let components = duration.components
        return .nanoseconds(components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000)
    }
}
#endif
