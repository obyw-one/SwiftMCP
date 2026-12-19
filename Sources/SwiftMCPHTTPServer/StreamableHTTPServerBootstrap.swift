#if os(macOS) || os(Linux)
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

/// A listening Streamable HTTP server. W4's conformance suite needs a real socket to round-trip against, which is
/// why the bootstrap lives beside the handler rather than in the test.
public struct StreamableHTTPServer: Sendable {
    public let router: StreamableRouter

    public init(router: StreamableRouter) { self.router = router }

    /// One running server. `port` is resolved, so a test may bind port 0 and still address it.
    public struct Running: Sendable {
        public let port: Int
        let channel: Channel
        let group: MultiThreadedEventLoopGroup

        public func shutdown() async throws {
            try? await channel.close()
            try await group.shutdownGracefully()
        }
    }

    /// Binds and starts serving. The bind policy is validated first: a plain-HTTP server may only take loopback.
    public func start(on bind: BindPolicy = BindPolicy()) async throws -> Running {
        try bind.validate()
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let handler = router
        do {
            let channel = try await ServerBootstrap(group: group)
                .serverChannelOption(.backlog, value: 16)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { channel in
                    channel.pipeline.configureHTTPServerPipeline().flatMap {
                        channel.pipeline.addHandler(StreamableHTTPHandler(router: handler))
                    }
                }
                .bind(host: bind.host, port: bind.port)
                .get()
            guard let port = channel.localAddress?.port else {
                try await group.shutdownGracefully()
                throw StreamableRefusal.plainBindNotLoopback(bind.host)
            }
            return Running(port: port, channel: channel, group: group)
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }
}
#endif
