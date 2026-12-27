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
    private let replyDelay: Duration
    private let codec = JSONCodec()

    /// - Parameters:
    ///   - answers: what to reply per method; a method with no entry is never answered.
    ///   - noise: lines written before each reply — a banner, a notification, a progress line.
    ///   - replyDelay: how long the scripted server takes to answer. The default answers inside
    ///     `send(_:)`, which queues the reply BEFORE the caller can suspend — so a client bug that
    ///     needs two requests genuinely in flight cannot reproduce against it. A non-zero delay is
    ///     what a real server does and is what lets a second request be admitted mid-flight.
    init(
        answers: [String: Answer], noise: [String] = [], stderrTail: String = "", alive: Bool = true,
        replyDelay: Duration = .zero
    ) {
        self.answers = answers
        self.noise = noise
        self.replyDelay = replyDelay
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
            answer(JSONRPCResponse(id: id, result: value))
        case .failure(let code, let message):
            answer(JSONRPCResponse(id: id, error: MCPError(code: code, message: message)))
        }
    }

    /// Answers now, or after `replyDelay` so the request is still in flight meanwhile.
    private func answer(_ response: JSONRPCResponse) {
        guard replyDelay > .zero else {
            feed(response)
            return
        }
        let delay = replyDelay
        Task.detached { [self] in
            try? await Task.sleep(for: delay)
            feed(response)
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

    /// Two concurrent calls must each receive their OWN reply.
    ///
    /// The reply loop reads from one shared line queue and `continue`s past any line whose id is
    /// not the one it awaits — which CONSUMES that line. Worse, `MCPLineMailbox` holds a SINGLE
    /// waiter slot, so the second reader EVICTS the first and drops its continuation: the first
    /// caller is never resumed, its own timeout timer cannot rescue it (`expire(id)` guards on
    /// `state.waiter?.id == id`, which now names the evictor), and neither can cancellation.
    ///
    /// THAT IS WHY THIS TEST NEVER AWAITS THE CALLS ON ITS OWN TASK. An evicted caller is
    /// UNKILLABLE — it ignores cancellation, so `.timeLimit` cannot end it and awaiting it here
    /// would hang the whole suite instead of failing this test. It held a fleet build slot for
    /// 19 minutes once, which is the expensive way to learn that a bound outside the hang is the
    /// only bound that works. The detached tasks may leak when the bug is present; that is the
    /// price of a red that reports instead of a red that hangs, and once serialisation lands
    /// there is no second waiter and nothing leaks.
    ///
    /// It waits on the CONDITION rather than a fixed sleep: both calls are bounded by the
    /// client's own 2 s request timeout, so a healthy pair finishes well inside the deadline on
    /// any machine, and a slow machine is not failed for being slow.
    @Test("two concurrent calls do not consume each other's reply", .timeLimit(.minutes(1)))
    func concurrentCallsEachGetTheirOwnReply() async throws {
        let server = ScriptedLineTransport(
            answers: [
                "initialize": .result(Self.handshake),
                "tools/call": .result(.object(["content": .array([.object(["text": .string("ok")])])])),
            ],
            replyDelay: .milliseconds(20))
        let client = MCPStdioToolClient(
            id: "shikki-db", transport: server,
            timeouts: .init(handshake: .seconds(2), request: .seconds(2)))

        let completed = LockedState(0)
        for specID in ["a", "b"] {
            Task.detached {
                _ = try? await client.call(
                    tool: "shi_spec_get", arguments: .object(["spec_id": .string(specID)]))
                completed.withLock { $0 += 1 }
            }
        }

        // WHY: wait on the condition, not a fixed sleep — a slow machine must not fail this.
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while completed.withLock({ $0 }) < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(
            completed.withLock { $0 } == 2,
            "a call never returned: its mailbox waiter was evicted by the other and cannot be resumed")
        #expect(
            server.writtenMethods.filter { $0 == "tools/call" }.count == 2,
            "both calls must reach the server; serialising must not drop one")
    }

    /// A transport that dies mid-flight must DRAIN the callers parked behind the turn,
    /// never strand them.
    ///
    /// They park before `send`, so no deadline reaches them — a waiter that is never
    /// resumed waits forever. What saves them is that `endTurn()` is called from a
    /// `defer`, so a throwing request still hands the turn on and the queue empties
    /// through fast failures. That property is one refactor from silent breakage:
    /// move `endTurn()` onto the success path and `close()` mid-flight becomes a
    /// permanent hang. Hence a test rather than a comment.
    ///
    /// The time limit matters: without it a regression here HANGS the suite instead of
    /// failing it, and a hang is far more expensive to diagnose than a red. For the same
    /// reason the calls are detached rather than run in a task group — a group AWAITS its
    /// children, so a stranded caller would hang the test instead of failing it.
    @Test("a transport that dies mid-flight drains the parked callers", .timeLimit(.minutes(1)))
    func closeMidFlightDrainsParkedCallers() async throws {
        let server = ScriptedLineTransport(
            answers: ["initialize": .result(Self.handshake), "tools/call": .silence],
            replyDelay: .milliseconds(10))
        let client = MCPStdioToolClient(
            id: "shikki-db", transport: server,
            timeouts: .init(handshake: .seconds(2), request: .milliseconds(200)))

        let parked = 4
        let returned = LockedState(0)
        for _ in 0..<parked {
            // WHY: detached — a task group awaits its children, so it would hang, not fail.
            Task.detached {
                do { _ = try await client.call(tool: "shi_spec_get", arguments: nil) } catch {}
                returned.withLock { $0 += 1 }
            }
        }
        try await Task.sleep(for: .milliseconds(60))
        server.kill(stderrTail: "server died mid-flight")

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while returned.withLock({ $0 }) < parked, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(returned.withLock { $0 } == parked, "a caller parked behind the turn was never resumed")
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
