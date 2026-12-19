#if os(macOS) || os(Linux)
import AsyncHTTPClient
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - SSEEventReader

/// Splits an SSE byte stream into events and stamps each completed event with the instant the
/// bytes carrying its terminator were read. Every candidate client feeds the same reader, so a
/// verdict never depends on how one of them happens to chunk its reads.
///
/// It accumulates BYTES rather than text: a chunk boundary can fall inside a multi-byte scalar,
/// and decoding each chunk on its own would either lose it or invent a replacement character.
struct SSEEventReader {
    private static let newline = UInt8(ascii: "\n")

    private var pending: [UInt8] = []

    /// The events completed by `chunk`, each stamped `elapsed`.
    mutating func ingest(_ chunk: some Sequence<UInt8>, at elapsed: Duration) -> [StreamSample] {
        pending.append(contentsOf: chunk)
        var samples: [StreamSample] = []
        while let terminator = Self.terminator(in: pending) {
            let block = Array(pending[pending.startIndex..<terminator])
            pending.removeFirst(terminator + 2)
            guard let index = Self.index(in: block) else { continue }
            samples.append(StreamSample(index: index, receivedAfter: elapsed))
        }
        return samples
    }

    private static func terminator(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 2 else { return nil }
        for position in 0...(bytes.count - 2) where bytes[position] == newline && bytes[position + 1] == newline {
            return position
        }
        return nil
    }

    private static func index(in block: [UInt8]) -> Int? {
        guard let text = String(bytes: block, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") where line.hasPrefix("id:") {
            return Int(line.dropFirst(3).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

// MARK: - ProbeClientRunning

/// One candidate under measurement.
public protocol ProbeClientRunning: Sendable {
    /// Which roster member this runner answers for.
    var candidate: ProbeCandidate { get }
    /// Reads the probe stream to its end and reports when each event arrived.
    func stream(from url: URL, timeline: ProbeTimeline) async throws -> [StreamSample]
}

/// Why a candidate could not read the stream. Never a verdict: a client that failed is reported
/// as a failure, not as one that buffered.
public enum ProbeClientError: Error, Equatable {
    case unusableURL(URL)
    case transportClosedEarly(ProbeCandidate)
}

// MARK: - Foundation URLSession

/// Candidate `foundationURLSessionDelegate`: Foundation's `URLSession` read through its data
/// delegate, the only streaming surface swift-corelibs-foundation offers on Linux.
public struct FoundationURLSessionProbeClient: ProbeClientRunning {
    public let candidate = ProbeCandidate.foundationURLSessionDelegate

    public init() {}

    public func stream(from url: URL, timeline: ProbeTimeline) async throws -> [StreamSample] {
        let collector = ProbeURLSessionCollector(timeline: timeline)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: collector, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        return try await collector.read(url: url, on: session)
    }
}

/// The delegate half of `FoundationURLSessionProbeClient`. Its state is a locked box because the
/// delegate queue and the awaiting task touch it from different threads.
private final class ProbeURLSessionCollector: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var reader = SSEEventReader()
        var samples: [StreamSample] = []
        var continuation: CheckedContinuation<[StreamSample], any Error>?
    }

    private let state = NIOLockedValueBox(State())
    private let timeline: ProbeTimeline

    init(timeline: ProbeTimeline) {
        self.timeline = timeline
    }

    func read(url: URL, on session: URLSession) async throws -> [StreamSample] {
        try await withCheckedThrowingContinuation { continuation in
            state.withLockedValue { $0.continuation = continuation }
            session.dataTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let elapsed = timeline.elapsed()
        state.withLockedValue { state in
            state.samples += state.reader.ingest(data, at: elapsed)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let finished = state.withLockedValue { state -> (CheckedContinuation<[StreamSample], any Error>?, [StreamSample]) in
            let continuation = state.continuation
            state.continuation = nil
            return (continuation, state.samples)
        }
        guard let continuation = finished.0 else { return }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(returning: finished.1)
        }
    }
}

// MARK: - AsyncHTTPClient

/// Candidate `asyncHTTPClient`: swift-server/async-http-client read through its response body
/// sequence. The shared client is used so the measurement carries no per-run start-up cost.
public struct AsyncHTTPClientProbeClient: ProbeClientRunning {
    public let candidate = ProbeCandidate.asyncHTTPClient

    public init() {}

    public func stream(from url: URL, timeline: ProbeTimeline) async throws -> [StreamSample] {
        var request = HTTPClientRequest(url: url.absoluteString)
        request.headers.add(name: "accept", value: "text/event-stream")
        let response = try await HTTPClient.shared.execute(request, timeout: .seconds(60))
        var reader = SSEEventReader()
        var samples: [StreamSample] = []
        for try await buffer in response.body {
            let elapsed = timeline.elapsed()
            samples += reader.ingest(buffer.readableBytesView, at: elapsed)
        }
        return samples
    }
}

// MARK: - NIOHTTP1

/// Candidate `nioHTTP1`: a bare SwiftNIO client pipeline, the floor the other two are read against.
public struct NIOHTTP1ProbeClient: ProbeClientRunning {
    public let candidate = ProbeCandidate.nioHTTP1

    public init() {}

    public func stream(from url: URL, timeline: ProbeTimeline) async throws -> [StreamSample] {
        guard let host = url.host, let port = url.port else { throw ProbeClientError.unusableURL(url) }
        let group = MultiThreadedEventLoopGroup.singleton
        let arrived = group.next().makePromise(of: [StreamSample].self)
        let path = url.path
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.pipeline.addHTTPClientHandlers().flatMapThrowing {
                    try channel.pipeline.syncOperations.addHandler(
                        ProbeCollectingHandler(timeline: timeline, host: host, path: path, arrived: arrived))
                }
            }
            .connect(host: host, port: port)
            .get()
        let samples = try await arrived.futureResult.get()
        try await channel.closeFuture.get()
        return samples
    }
}

/// Sends the request on connect and reports each event as it is read.
private final class ProbeCollectingHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let timeline: ProbeTimeline
    private let host: String
    private let path: String
    private let arrived: EventLoopPromise<[StreamSample]>
    private var reader = SSEEventReader()
    private var samples: [StreamSample] = []
    private var isReported = false

    init(timeline: ProbeTimeline, host: String, path: String, arrived: EventLoopPromise<[StreamSample]>) {
        self.timeline = timeline
        self.host = host
        self.path = path
        self.arrived = arrived
    }

    func channelActive(context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "host", value: host)
        headers.add(name: "accept", value: "text/event-stream")
        context.write(wrapOutboundOut(.head(HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: headers))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head:
            break
        case .body(let buffer):
            let elapsed = timeline.elapsed()
            samples += reader.ingest(buffer.readableBytesView, at: elapsed)
        case .end:
            report(.success(samples))
            context.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        report(.failure(ProbeClientError.transportClosedEarly(.nioHTTP1)))
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        report(.failure(error))
        context.close(promise: nil)
    }

    private func report(_ result: Result<[StreamSample], any Error>) {
        guard !isReported else { return }
        isReported = true
        arrived.completeWith(result)
    }
}
#endif
