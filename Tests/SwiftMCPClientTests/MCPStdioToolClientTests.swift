import CoreKit
import Foundation
import SwiftMCPCore
import Testing

@testable import SwiftMCPClient

/// A server that answers from a script, so the JSON-RPC conversation is tested without spawning anything.
///
/// A lock-guarded final class rather than an actor because ``MCPLineTransport/send(_:)`` is synchronous by design —
/// the write side of a pipe does not suspend — and the read side reuses the real ``MCPLineMailbox``, so the framing
/// under test is the production one.
final class ScriptedLineTransport: MCPLineTransport, Sendable {

    /// What the scripted server does when a method arrives.
    enum Answer: Sendable {
        case result(JSONValue)
        case failure(code: Int, message: String)
        case silence
    }

    private struct State: Sendable {
        var written: [JSONRPCRequest] = []
        var notifications: [String] = []
        var alive = true
        var tail = ""
    }

    private let mailbox = MCPLineMailbox()
    private let state = LockedState(State())
    private let answers: [String: Answer]
    private let noise: [String]
    private let codec = JSONCodec()

    /// - Parameters:
    ///   - answers: what to reply per method; a method with no entry is never answered.
    ///   - noise: lines written before each reply — a banner, a notification, a progress line.
    init(answers: [String: Answer], noise: [String] = [], stderrTail: String = "", alive: Bool = true) {
        self.answers = answers
        self.noise = noise
        state.withLock {
            $0.alive = alive
            $0.tail = stderrTail
        }
    }

    var writtenMethods: [String] { state.withLock { $0.written.map(\.method) } }
    var notificationsSent: [String] { state.withLock { $0.notifications } }
    var isAlive: Bool { state.withLock { $0.alive } }
    var diagnosticTail: String { state.withLock { $0.tail } }

    func kill(stderrTail: String) {
        state.withLock {
            $0.alive = false
            $0.tail = stderrTail
        }
        mailbox.close()
    }

    func send(_ line: Data) throws {
        guard isAlive else { throw CocoaError(.fileWriteUnknown) }
        guard let request = try? codec.decode(JSONRPCRequest.self, from: line) else { return }
        guard let id = request.id else {
            state.withLock { $0.notifications.append(request.method) }
            return
        }
        state.withLock { $0.written.append(request) }
        for text in noise { mailbox.feed(Data((text + "\n").utf8)) }
        switch answers[request.method] ?? .silence {
        case .silence:
            return
        case .result(let value):
            feed(JSONRPCResponse(id: id, result: value))
        case .failure(let code, let message):
            feed(JSONRPCResponse(id: id, error: MCPError(code: code, message: message)))
        }
    }

    func nextLine(within limit: Duration) async -> MCPLineMailbox.Reply {
        await mailbox.next(within: limit)
    }

    private func feed(_ response: JSONRPCResponse) {
        guard var data = try? codec.encode(response) else { return }
        data.append(UInt8(ascii: "\n"))
        mailbox.feed(data)
    }
}

/// Spec f8a3c2d9 W12: the transport every locally-installed MCP server actually speaks.
@Suite("MCPStdioToolClient talks JSON-RPC to a server on stdin and stdout (W12)")
struct MCPStdioToolClientTests {

    private static let oneTool = JSONValue.object([
        "tools": .array([
            .object([
                "name": .string("shi_spec_get"),
                "description": .string("Reads a spec."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object(["spec_id": .object(["type": .string("string")])]),
                ]),
            ]),
        ]),
    ])

    private static let handshake = JSONValue.object(["protocolVersion": .string("2025-06-18")])

    private func makeSUT(
        answers: [String: ScriptedLineTransport.Answer],
        noise: [String] = [],
        stderrTail: String = "",
        timeouts: MCPStdioToolClient.Timeouts = .init(handshake: .milliseconds(300), request: .milliseconds(300))
    ) -> (client: MCPStdioToolClient, server: ScriptedLineTransport) {
        let server = ScriptedLineTransport(answers: answers, noise: noise, stderrTail: stderrTail)
        return (MCPStdioToolClient(id: "shikki-db", transport: server, timeouts: timeouts), server)
    }

    @Test("T-W12-10: tools/list comes back as descriptors, after an initialize and its notification")
    func listToolsHandshakesThenDecodes() async throws {
        let sut = makeSUT(answers: ["initialize": .result(Self.handshake), "tools/list": .result(Self.oneTool)])

        let tools = try await sut.client.listTools()

        #expect(tools.map(\.name) == ["shi_spec_get"])
        #expect(tools.first?.description == "Reads a spec.")
        #expect(sut.server.writtenMethods == ["initialize", "tools/list"])
        #expect(
            sut.server.notificationsSent == ["notifications/initialized"],
            "the spec requires the notification before any request after initialize")
    }

    @Test("T-W12-11: the handshake happens once, however many calls follow")
    func theHandshakeHappensOnce() async throws {
        let sut = makeSUT(answers: [
            "initialize": .result(Self.handshake),
            "tools/list": .result(Self.oneTool),
            "tools/call": .result(.object(["content": .array([])])),
        ])

        _ = try await sut.client.listTools()
        _ = try await sut.client.call(tool: "shi_spec_get", arguments: .object(["spec_id": .string("x")]))
        _ = try await sut.client.listTools()

        #expect(sut.server.writtenMethods.filter { $0 == "initialize" }.count == 1)
        #expect(sut.server.notificationsSent.count == 1)
    }

    @Test("T-W12-12: a banner or a notification on stdout is stepped over, not mistaken for the reply")
    func chattyStdoutDoesNotDesynchroniseTheConversation() async throws {
        let sut = makeSUT(
            answers: ["initialize": .result(Self.handshake), "tools/list": .result(Self.oneTool)],
            noise: [
                "Starting server, reading config…",
                #"{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info"}}"#,
                #"{"jsonrpc":"2.0","id":9999,"result":{"tools":[]}}"#,
            ])

        let tools = try await sut.client.listTools()

        #expect(tools.map(\.name) == ["shi_spec_get"], "the reply is matched by id, not taken as the next line")
    }

    @Test("T-W12-13: tools/call hands back the server's result envelope")
    func callReturnsTheResultEnvelope() async throws {
        let content = JSONValue.object([
            "content": .array([.object(["type": .string("text"), "text": .string("7 waves")])])
        ])
        let sut = makeSUT(answers: ["initialize": .result(Self.handshake), "tools/call": .result(content)])

        let reply = try await sut.client.call(tool: "shi_spec_get", arguments: nil)

        #expect(reply["content"]?.arrayValue?.count == 1)
        let request = try #require(sut.server.writtenMethods.last)
        #expect(request == "tools/call")
    }

    @Test("T-W12-14: a JSON-RPC error names the server, the method and the code")
    func aServerErrorIsTyped() async throws {
        let sut = makeSUT(answers: [
            "initialize": .result(Self.handshake),
            "tools/call": .failure(code: MCPError.methodNotFound, message: "no such tool"),
        ])

        await #expect(throws: MCPStdioClientError.self) {
            _ = try await sut.client.call(tool: "nope", arguments: nil)
        }
        do {
            _ = try await sut.client.call(tool: "nope", arguments: nil)
        } catch let error as MCPStdioClientError {
            #expect(error.description.contains("shikki-db"))
            #expect(error.description.contains("tools/call"))
            #expect(error.description.contains("no such tool"))
        }
    }

    @Test("T-W12-15: a silent server times out and the refusal carries its stderr")
    func aSilentServerTimesOutWithItsDiagnostic() async throws {
        let sut = makeSUT(
            answers: ["initialize": .silence],
            stderrTail: "could not open the database: connection refused")

        do {
            _ = try await sut.client.listTools()
            Issue.record("a server that never answers must not look like success")
        } catch let error as MCPStdioClientError {
            #expect(error.description.contains("connection refused"), "the one refusal an operator can act on")
            #expect(error.description.contains("initialize"))
        }
    }

    @Test("T-W12-16: a server that says nothing at all says so, rather than leaving an empty reason")
    func aSilentServerWithNoStderrSaysSo() async throws {
        let sut = makeSUT(answers: ["initialize": .silence])

        do {
            _ = try await sut.client.listTools()
            Issue.record("expected a timeout")
        } catch let error as MCPStdioClientError {
            #expect(error.description.contains("wrote nothing to stderr"))
        }
    }

    @Test("T-W12-17: a server whose output ends mid-request is reported as ended, not as a timeout")
    func outputEndingIsItsOwnFailure() async throws {
        let sut = makeSUT(answers: ["initialize": .silence], timeouts: .init(handshake: .seconds(5), request: .seconds(5)))

        async let attempt: [MCPToolDescriptor] = sut.client.listTools()
        try await Task.sleep(for: .milliseconds(100))
        sut.server.kill(stderrTail: "exit status 1")

        do {
            _ = try await attempt
            Issue.record("expected the closed output to surface")
        } catch let error as MCPStdioClientError {
            #expect(error.description.contains("closed its output"))
            #expect(error.description.contains("exit status 1"))
        }
    }

    @Test("T-W12-18: a dead server is refused before a line is written")
    func aDeadServerIsRefusedUpFront() async throws {
        let server = ScriptedLineTransport(answers: [:], stderrTail: "killed", alive: false)
        let client = MCPStdioToolClient(id: "moto", transport: server)

        do {
            _ = try await client.listTools()
            Issue.record("expected a refusal")
        } catch let error as MCPStdioClientError {
            #expect(error.description.contains("'moto' is not running"))
            #expect(error.description.contains("killed"))
        }
        #expect(server.writtenMethods.isEmpty)
    }

    @Test("T-W12-19: a tools/list result with no tools array is a malformed reply, not an empty toolset")
    func aMissingToolsArrayIsMalformed() async throws {
        let sut = makeSUT(answers: [
            "initialize": .result(Self.handshake),
            "tools/list": .result(.object(["unexpected": .string("shape")])),
        ])

        do {
            _ = try await sut.client.listTools()
            Issue.record("an unreadable toolset must never be reported as zero tools")
        } catch let error as MCPStdioClientError {
            #expect(error.description.contains("not JSON-RPC") || error.description.contains("tools"))
        }
    }
}
