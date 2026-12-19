import AsyncHTTPClient
import Foundation
import SwiftMCPCore
import SwiftMCPHTTPClientApple
import SwiftMCPHTTPClientNIO
import SwiftMCPHTTPServer
import Testing

/// W4 of spec f8a3c2d9: the Streamable HTTP clients. One conformance suite drives both transports, so the Apple
/// and Linux halves cannot drift apart silently.
@Suite("SwiftMCP Streamable HTTP client")
struct SwiftMCPStreamableClientTests {

    /// Every transport under test, named, so a failure says which half broke.
    static func transports(httpClient: HTTPClient) -> [(name: String, transport: any MCPHTTPTransport)] {
        var all: [(String, any MCPHTTPTransport)] = [("nio", NIOStreamableClient(client: httpClient))]
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        all.append(("apple", AppleStreamableClient()))
        #endif
        return all.map { (name: $0.0, transport: $0.1) }
    }

    /// Runs `body` with a client that is always shut down, including when the body throws: AsyncHTTPClient traps
    /// in `deinit` if a client is dropped while running, which would turn one failed expectation into a crash.
    static func withHTTPClient<T>(_ body: (HTTPClient) async throws -> T) async throws -> T {
        let client = HTTPClient(eventLoopGroupProvider: .singleton)
        do {
            let result = try await body(client)
            try await client.shutdown()
            return result
        } catch {
            try? await client.shutdown()
            throw error
        }
    }

    static func endpoint(port: Int) throws -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = BindPolicy().host
        components.port = port
        components.path = "\u{2F}mcp"
        return try #require(components.url)
    }

    // MARK: - T-21

    @Test("T-21 every transport round-trips against the W3 server")
    func roundTrip() async throws {
        // WHY: this asserted the stub's reply (200 + {}) so it passed without a served request — with no MCPServer wired there is no answer to render and 202 is the honest status, so it now initializes against a real server.
        let (running, url) = try await ServedRequestEndToEndTests.serve()
        try await Self.withHTTPClient { httpClient in
            for pair in Self.transports(httpClient: httpClient) {
                let answer = try await pair.transport.send(
                    ServedRequestEndToEndTests.request(url, ServedRequestEndToEndTests.initialize))
                #expect(answer.status == 200, "\(pair.name) did not reach the server")
                #expect(answer.headers["content-type"] == "application/json",
                        "\(pair.name) was not answered with JSON")
                #expect(answer.headers["mcp-session-id"] != nil,
                        "\(pair.name) was not issued a session by initialize")
                #expect(pair.transport.streams, "\(pair.name) must declare that it can stream")
            }
        }
        try await running.shutdown()
    }

    @Test("T-21a a transport that asks for a stream is answered with one")
    func streamNegotiated() async throws {
        let server = StreamableHTTPServer(router: StreamableRouter(policy: StreamableHTTPPolicy(), isInitialize: { _ in true }))
        let running = try await server.start()
        try await Self.withHTTPClient { httpClient in
            for pair in Self.transports(httpClient: httpClient) {
                let request = MCPHTTPRequest(
                    method: .post, url: try Self.endpoint(port: running.port),
                    headers: [(name: "accept", value: "text/event-stream")], body: Data("{}".utf8))
                let answer = try await pair.transport.send(request)
                #expect(answer.headers["content-type"] == "text/event-stream", "\(pair.name) was not given a stream")
            }
        }
        try await running.shutdown()
    }

    @Test("T-21b a foreign Origin is refused over the wire, not just in the policy")
    func originRefusedOverTheWire() async throws {
        let policy = StreamableHTTPPolicy(origins: OriginPolicy(allowed: ["https://app.example.test"]))
        let server = StreamableHTTPServer(router: StreamableRouter(policy: policy, isInitialize: { _ in true }))
        let running = try await server.start()
        try await Self.withHTTPClient { httpClient in
            for pair in Self.transports(httpClient: httpClient) {
                let request = MCPHTTPRequest(
                    method: .post, url: try Self.endpoint(port: running.port),
                    headers: [(name: "origin", value: "https://evil.example.test")], body: Data("{}".utf8))
                let answer = try await pair.transport.send(request)
                #expect(answer.status == 403, "\(pair.name) was not refused")
            }
        }
        try await running.shutdown()
    }

    // MARK: - T-22

    @Test("T-22 a dropped stream resumes from the last event instead of re-sending")
    func resumeWithoutResending() {
        let policy = ResumePolicy()
        #expect(policy.decide(lastEventID: 7, attempt: 1, serverCanReplay: true) == .resume(from: 7))
        #expect(policy.decide(lastEventID: nil, attempt: 1, serverCanReplay: true) == .startFresh,
                "a client that saw nothing yet has nothing to resume from")

        let events = MCPHTTPEvent.parse(sse: Data("id: 7\ndata: seven\n\nid: 8\ndata: eight\n\n".utf8))
        #expect(events.map(\.sequence) == [7, 8])
        #expect(events.last?.data == Data("eight".utf8))
    }

    // MARK: - T-23

    @Test("T-23 back-off grows and is bounded by its ceiling, with an injected jitter source")
    func backoffBounds() {
        let schedule = BackoffSchedule(
            base: .milliseconds(200), ceiling: .seconds(30), maxAttempts: 8,
            jitterFraction: 0.25, jitter: FixedJitter(0.5))
        let first = schedule.delay(forAttempt: 1)
        let second = schedule.delay(forAttempt: 2)
        #expect(first == .milliseconds(200), "no jitter at the midpoint fraction")
        #expect(second > first, "the delay grows")
        for attempt in 1...40 {
            #expect(schedule.delay(forAttempt: attempt) <= schedule.ceiling,
                    "attempt \(attempt) exceeded the ceiling")
        }
        #expect(schedule.delay(forAttempt: 0) == .zero)
    }

    // MARK: - T-24

    @Test("T-24 jitter moves the delay either side of the plain value, and never past the ceiling")
    func jitterIsInjected() {
        let plain = BackoffSchedule(jitterFraction: 0.25, jitter: FixedJitter(0.5)).delay(forAttempt: 3)
        let low = BackoffSchedule(jitterFraction: 0.25, jitter: FixedJitter(0)).delay(forAttempt: 3)
        let high = BackoffSchedule(jitterFraction: 0.25, jitter: FixedJitter(1)).delay(forAttempt: 3)
        #expect(low < plain, "the lowest fraction shortens the wait")
        #expect(high > plain, "the highest fraction lengthens it")

        let atCeiling = BackoffSchedule(base: .seconds(60), ceiling: .seconds(30), jitterFraction: 0.5, jitter: FixedJitter(1))
        #expect(atCeiling.delay(forAttempt: 1) == .seconds(30), "jitter may not push a delay past the ceiling")
    }

    // MARK: - T-25

    @Test("T-25 an unreplayable request fails replayGapExceeded, after the bounded wait and not before")
    func replayGapIsTyped() {
        let policy = ResumePolicy(schedule: BackoffSchedule(maxAttempts: 3))
        #expect(policy.decide(lastEventID: 4, attempt: 1, serverCanReplay: false) == .giveUp(.replayGapExceeded(lastSeen: 4)))
        #expect(policy.decide(lastEventID: 4, attempt: 4, serverCanReplay: true) == .giveUp(.reconnectBudgetExhausted(attempts: 4)),
                "the budget is what bounds the wait")
        #expect(policy.decide(lastEventID: 4, attempt: 3, serverCanReplay: true) == .resume(from: 4),
                "the last attempt inside the budget still resumes")

        let window = ReplayLog(window: 300)
        #expect(window.outlives(backoffCeiling: policy.schedule.totalWorstCaseSeconds),
                "the server's replay window must outlive everything this schedule can wait")
    }

    // MARK: - T-25a

    @Test("T-25a the suite covers the client its platform ships, and both share one parser and one policy")
    func platformCoverage() async throws {
        let names = try await Self.withHTTPClient { httpClient in
            Self.transports(httpClient: httpClient).map(\.name)
        }
        #expect(names.contains("nio"), "the NIO client is built on macOS and on Linux")
        #if os(macOS)
        #expect(names.contains("apple"), "the Apple client is covered on macOS")
        #expect(names.count == 2)
        #else
        #expect(names.count == 1, "off Apple the suite runs the NIO client alone")
        #endif

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        precondition(FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path),
                     "run through kagami from the package root")
        let sources = root.appending(path: "Sources")
        for target in ["SwiftMCPHTTPClientApple", "SwiftMCPHTTPClientNIO"] {
            let files = try FileManager.default.contentsOfDirectory(at: sources.appending(path: target), includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(text.contains("MCPHTTPEvent.parse(sse:"), "\(target) must use the shared SSE parser")
                #expect(text.contains("ResumePolicy"), "\(target) must carry the shared resume policy")
            }
        }
    }
}
