#if os(macOS) || os(Linux)
import AsyncHTTPClient
import enum CoreKit.JSONValue
import Foundation
import NIOCore
import SwiftMCPCore
import SwiftMCPHTTPClientApple
import SwiftMCPHTTPClientNIO
import SwiftMCPHTTPServer
import SwiftMCPOutput
import SwiftMCPServer
import Testing

/// One registered tool, so an end-to-end call has something real to answer with.
struct EchoTool: MCPTool {
    static let name = "echo"
    static let description = "Returns the text it was given."
    static var inputSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(["text": .object(["type": .string("string")])]),
        ])
    }

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        guard case .object(let fields)? = params, case .string(let text)? = fields["text"] else {
            return .object(["content": .array([.object(["type": .string("text"), "text": .string("")])])])
        }
        return .object(["content": .array([.object(["type": .string("text"), "text": .string("echo: \(text)")])])])
    }
}

/// The clients this platform has. Every served-request test runs over each of them.
enum ClientTransport: CaseIterable, Sendable {
    #if canImport(Darwin)
    case apple
    #endif
    case nio

    func withClient(_ body: (any MCPHTTPTransport) async throws -> Void) async throws {
        switch self {
        #if canImport(Darwin)
        case .apple:
            try await body(AppleStreamableClient())
        #endif
        case .nio:
            try await SwiftMCPStreamableClientTests.withHTTPClient { try await body(NIOStreamableClient(client: $0)) }
        }
    }
}

@Suite("a served request: the transport actually reaches MCPServer")
struct ServedRequestEndToEndTests {
    /// A server with one tool, bound on loopback, with its origin allowed.
    static func serve(renderer: any MCPOutputRendering = CompactJSONOutput()) async throws -> (StreamableHTTPServer.Running, URL) {
        let mcp = MCPServer(name: "swiftmcp-e2e", version: "0.0.1", outputRenderer: renderer)
        try await mcp.register(EchoTool())
        let policy = StreamableHTTPPolicy(origins: OriginPolicy(allowed: ["http://127.0.0.1"]))
        let server = StreamableHTTPServer(router: StreamableRouter(policy: policy), messages: mcp)
        let running = try await server.start(on: BindPolicy(port: 0))
        let url = try #require(URL(string: "http://127.0.0.1:\(running.port)/mcp"))
        return (running, url)
    }

    static func request(_ url: URL, _ body: String, session: String? = nil) -> MCPHTTPRequest {
        var headers = [(name: "origin", value: "http://127.0.0.1"), (name: "accept", value: "application/json")]
        if let session { headers.append((name: "mcp-session-id", value: session)) }
        return MCPHTTPRequest(method: .post, url: url, headers: headers, body: Data(body.utf8))
    }

    static let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#
    static let callEcho = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#

    @Test("T-23 initialize then a real tools/call, answered by the tool", arguments: ClientTransport.allCases)
    func clientCallsATool(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let opened = try await client.send(Self.request(url, Self.initialize))
            #expect(opened.status == 200, "initialize must be served without a session")
            let session = try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value,
                                       "initialize must issue Mcp-Session-Id")

            let answer = try await client.send(Self.request(url, Self.callEcho, session: session))
            let text = try #require(String(bytes: answer.body, encoding: .utf8))
            #expect(answer.status == 200)
            #expect(text.contains("echo: hi"), "the tool must have run; got \(text)")
            #expect(!text.contains("\"error\""), "a registered tool must not answer an error: \(text)")
        }
    }

    @Test("T-24 a call with no session is refused, and the refusal is not an empty 200", arguments: ClientTransport.allCases)
    func callWithoutSessionIsRefused(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let answer = try await client.send(Self.request(url, Self.callEcho))
            #expect(answer.status == 404, "a tools/call without a session must not be served")
        }
    }

    @Test("T-25 a notification has no id, so the answer is 202 with no JSON-RPC body", arguments: ClientTransport.allCases)
    func notificationIsAccepted(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let opened = try await client.send(Self.request(url, Self.initialize))
            let session = try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value)

            let note = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
            let answer = try await client.send(Self.request(url, note, session: session))
            #expect(answer.status == 202, "a notification is accepted, not answered")
            #expect(answer.body.isEmpty, "a notification must not carry a JSON-RPC body back")
        }
    }

    @Test("T-26 malformed JSON is a JSON-RPC parse error, not a crash and not a silent 200", arguments: ClientTransport.allCases)
    func malformedBodyIsAParseError(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let opened = try await client.send(Self.request(url, Self.initialize))
            let session = try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value)

            let answer = try await client.send(Self.request(url, "{not json", session: session))
            let text = try #require(String(bytes: answer.body, encoding: .utf8))
            #expect(text.contains("-32700"), "a parse error is -32700; got \(text)")
        }
    }

    @Test("T-27 a body past the ceiling is refused 413 before it is parsed", arguments: ClientTransport.allCases)
    func oversizedBodyIsRefused(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let opened = try await client.send(Self.request(url, Self.initialize))
            let session = try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value)

            let huge = String(repeating: "a", count: StreamableHTTPPolicy.defaultMaxBodyBytes + 1)
            let body = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"echo","arguments":{"text":""# + huge + #""}}}"#
            let answer = try await client.send(Self.request(url, body, session: session))
            #expect(answer.status == 413, "an oversized body must be refused, not buffered")
        }
    }

    @Test("T-28 an SSE answer carries event ids, and Last-Event-ID replays from the log", arguments: ClientTransport.allCases)
    func streamCarriesIdsAndReplays(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let opened = try await client.send(Self.request(url, Self.initialize))
            let session = try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value)

            var streamed = MCPHTTPRequest(
                method: .post, url: url,
                headers: [(name: "origin", value: "http://127.0.0.1"),
                          (name: "accept", value: "text/event-stream"),
                          (name: "mcp-session-id", value: session),
                      ],
                body: Data(Self.callEcho.utf8))
            var ids: [String] = []
            var payloads: [String] = []
            for try await event in client.events(for: streamed) {
                if let id = event.id { ids.append(id) }
                payloads.append(String(bytes: event.data, encoding: .utf8) ?? "")
            }
            #expect(!ids.isEmpty, "an SSE answer must carry event ids so a client can resume")
            #expect(payloads.contains { $0.contains("echo: hi") }, "the stream must carry the tool's answer")

            streamed = MCPHTTPRequest(
                method: .post, url: url,
                headers: [(name: "origin", value: "http://127.0.0.1"),
                          (name: "accept", value: "text/event-stream"),
                          (name: "mcp-session-id", value: session),
                          (name: "last-event-id", value: "0"),
                      ],
                body: Data(Self.callEcho.utf8))
            var replayed: [String] = []
            for try await event in client.events(for: streamed) {
                replayed.append(String(bytes: event.data, encoding: .utf8) ?? "")
            }
            #expect(!replayed.isEmpty, "Last-Event-ID must replay what the log still holds")
        }
    }

    @Test("T-29 a tool answer comes back in TOON through HTTP when the server renders TOON", arguments: ClientTransport.allCases)
    func toonAnswerOverHTTP(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve(renderer: ToonOutput())
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let opened = try await client.send(Self.request(url, Self.initialize))
            let session = try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value)

            let answer = try await client.send(Self.request(url, Self.callEcho, session: session))
            let text = try #require(String(bytes: answer.body, encoding: .utf8))
            #expect(answer.status == 200)
            // WHY: the protocol fixes the JSON-RPC envelope; only the tool's CONTENT is free to be TOON.
            #expect(text.contains("echo: hi"), "the tool's answer must survive the TOON rendering: \(text)")
            #expect(text.contains("jsonrpc"), "the envelope stays JSON-RPC whatever the content rendering is")
        }
    }

    @Test("T-30 a session id the table never issued is refused 404, not served", arguments: ClientTransport.allCases)
    func forgedSessionIsRefused(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            let forged = "11111111-2222-3333-4444-555555555555"
            let answer = try await client.send(Self.request(url, Self.callEcho, session: forged))
            let text = try #require(String(bytes: answer.body, encoding: .utf8))
            #expect(answer.status == 404, "an unknown session must not be served; got \(answer.status) \(text)")
            #expect(text.contains(forged), "the refusal names the session it did not know")
        }
    }

    @Test("T-31 a session that resumes never receives another session's events", arguments: ClientTransport.allCases)
    func replayStaysInsideItsSession(over transport: ClientTransport) async throws {
        let (running, url) = try await Self.serve()
        defer { Task { try? await running.shutdown() } }
        try await transport.withClient { client in
            func open() async throws -> String {
                let opened = try await client.send(Self.request(url, Self.initialize))
                return try #require(opened.headers.first { $0.key.lowercased() == "mcp-session-id" }?.value)
            }
            func stream(_ text: String, session: String, after lastEventID: String? = nil) async throws -> [String] {
                var headers = [(name: "origin", value: "http://127.0.0.1"), (name: "accept", value: "text/event-stream"),
                               (name: "mcp-session-id", value: session),]
                if let lastEventID { headers.append((name: "last-event-id", value: lastEventID)) }
                let body = Self.callEcho.replacingOccurrences(of: #""hi""#, with: "\"\(text)\"")
                let request = MCPHTTPRequest(method: .post, url: url, headers: headers, body: Data(body.utf8))
                var payloads: [String] = []
                for try await event in client.events(for: request) {
                    payloads.append(String(bytes: event.data, encoding: .utf8) ?? "")
                }
                return payloads
            }

            let first = try await open()
            let second = try await open()
            #expect(try await stream("private to the first", session: first).contains { $0.contains("private to the first") })
            let resumed = try await stream("second", session: second, after: "0")
            #expect(!resumed.contains { $0.contains("private to the first") }, "one client read another client's answer: \(resumed)")
            let own = try await stream("again", session: first, after: "0")
            #expect(own.contains { $0.contains("private to the first") }, "a session still replays its own events")
        }
    }
}
#endif
