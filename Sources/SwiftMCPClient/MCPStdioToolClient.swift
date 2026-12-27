import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Logging
import SwiftMCPCore

// MARK: - Errors

/// Why a conversation with a stdio MCP server could not be had.
///
/// Every case carries the server's id, because a loop binds several at once and "the tool list failed" names none of
/// them. The ones that can be caused by the server dying carry its error output too: a server that fails to start
/// says why on stderr and writes nothing at all on stdout, so a bare timeout is the one refusal nobody can act on.
public enum MCPStdioClientError: Error, Equatable, Sendable, CustomStringConvertible {

    /// The server did not answer in time.
    case timedOut(server: String, method: String, after: Duration, stderrTail: String)

    /// The server answered the request with a JSON-RPC error.
    case serverError(server: String, method: String, code: Int, message: String)

    /// The server's output could not be read as JSON-RPC.
    case malformedReply(server: String, method: String, detail: String)

    /// The server's output ended: it exited, or closed its stdout.
    case outputEnded(server: String, method: String, stderrTail: String)

    /// The server process is gone.
    case notRunning(server: String, stderrTail: String)

    public var description: String {
        switch self {
        case .timedOut(let server, let method, let limit, let tail):
            "'\(server)' did not answer \(method) within \(limit).\(Self.because(tail))"
        case .serverError(let server, let method, let code, let message):
            "'\(server)' refused \(method): \(message) (JSON-RPC \(code))."
        case .malformedReply(let server, let method, let detail):
            "'\(server)' answered \(method) with something that is not JSON-RPC: \(detail)."
        case .outputEnded(let server, let method, let tail):
            "'\(server)' closed its output during \(method).\(Self.because(tail))"
        case .notRunning(let server, let tail):
            "'\(server)' is not running.\(Self.because(tail))"
        }
    }

    private static func because(_ tail: String) -> String {
        let trimmed = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? " It wrote nothing to stderr." : " Its last error output was: \(trimmed)"
    }
}

// MARK: - MCPMethod

/// The JSON-RPC methods this client sends.
///
/// A method name reaches three places — the request, the refusal that names what failed, and the log line — so it is
/// a case rather than a literal repeated at each one.
enum MCPMethod: String, Sendable {
    case initialize
    case initialized = "notifications/initialized"
    case listTools = "tools/list"
    case callTool = "tools/call"
}

// MARK: - MCPStdioToolClient

/// An ``MCPToolClient`` over a server speaking JSON-RPC on stdin and stdout.
///
/// The transport every locally-installed MCP server already speaks — `shikki-mcp`, `shi mcp-serve`, `moto mcp-serve`
/// — and the one ``MCPHTTPToolClient`` cannot replace, because those servers are started as child processes rather
/// than listened for on a port.
///
/// An actor because the channel is one duplex pipe: two `tools/call`s racing on it would interleave their lines and
/// read each other's replies. Serialising here is what makes the client safe to hand to a tool loop that may dispatch
/// several calls in a turn.
public actor MCPStdioToolClient: MCPToolClient {

    /// How long one request may wait before the client gives up on it.
    public struct Timeouts: Sendable, Equatable {
        /// The handshake, which on a cold server includes its own startup.
        public var handshake: Duration
        /// Any later request.
        public var request: Duration

        public init(handshake: Duration = .seconds(60), request: Duration = .seconds(120)) {
            self.handshake = handshake
            self.request = request
        }
    }

    nonisolated public let id: String

    private let transport: any MCPLineTransport
    private let revision: MCPProtocolRevision
    private let timeouts: Timeouts
    private let logger: Logger
    private let codec = JSONCodec()
    private var nextRequestID = 1
    private var handshaken = false

    /// One request owns the transport at a time; later callers wait in arrival order.
    ///
    /// The reply loop reads from a SHARED line queue and skips any line whose id is not
    /// the one it is waiting for — so a second request admitted mid-flight consumes and
    /// DISCARDS the first one's reply, and both time out having eaten each other's
    /// answer. An actor does not prevent this: `awaitReply` suspends on the transport,
    /// and a suspension is exactly where reentrancy happens.
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Wraps a transport that is already connected to a server.
    public init(
        id: String,
        transport: any MCPLineTransport,
        revision: MCPProtocolRevision = .v2025_06_18,
        timeouts: Timeouts = Timeouts(),
        logger: Logger = Logger(label: "swiftmcp.client.stdio")
    ) {
        self.id = id
        self.transport = transport
        self.revision = revision
        self.timeouts = timeouts
        self.logger = logger
    }

    // MARK: - MCPToolClient

    public func listTools() async throws -> [MCPToolDescriptor] {
        let result = try await request(method: .listTools, params: nil)
        guard let tools = result["tools"]?.arrayValue else {
            throw MCPStdioClientError.malformedReply(
                server: id, method: MCPMethod.listTools.rawValue, detail: "the result carries no 'tools' array")
        }
        return try tools.map { entry in
            do {
                return try codec.decode(MCPToolDescriptor.self, from: codec.encode(entry))
            } catch {
                throw MCPStdioClientError.malformedReply(
                    server: id, method: MCPMethod.listTools.rawValue,
                    detail: "a tool entry is not a descriptor: \(error)")
            }
        }
    }

    public func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        .object(
            try await request(
                method: .callTool,
                params: .object(["name": .string(name), "arguments": arguments ?? .object([:])])))
    }

    /// Ends the conversation. A child transport is asked to stop; an already-dead one is left alone.
    public func close() {
        #if os(macOS) || os(Linux)
        (transport as? MCPChildProcess)?.stop()
        #endif
        handshaken = false
    }

    // MARK: - The conversation

    /// Sends one request and returns its result object, performing the handshake first if it has not happened.
    ///
    /// Takes the transport for the whole exchange. The turn covers the handshake too:
    /// `handshakeIfNeeded` is a `guard !handshaken` followed by an await, so two concurrent
    /// first calls would otherwise both send `initialize`.
    private func request(method: MCPMethod, params: JSONValue?) async throws -> [String: JSONValue] {
        await takeTurn()
        defer { endTurn() }
        try await handshakeIfNeeded()
        return try await send(method: method, params: params, within: timeouts.request)
    }

    /// Takes the transport, waiting behind whoever holds it.
    ///
    /// Parking uses a plain continuation rather than `withTaskCancellationHandler`, so it is
    /// not cancellation-aware: a cancelled waiter observes cancellation only when its turn
    /// arrives, then throws at its next suspension. Nothing leaks and nothing deadlocks —
    /// cancellation is LATE, bounded by the turn ahead of it. Making it prompt means a handler
    /// that can fire CONCURRENTLY with `endTurn()` resuming the same waiter, which needs a
    /// resumed-flag read and written under the actor; getting that wrong is
    /// SWIFT TASK CONTINUATION MISUSE, a crash rather than a late cancel. Deliberately not
    /// traded for in the change that fixes reply theft — reach for it knowingly.
    private func takeTurn() async {
        guard isBusy else {
            isBusy = true
            return
        }
        // WHY: a plain continuation — see this method's note on the double-resume hazard.
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Hands the transport to the next caller in arrival order, or releases it.
    ///
    /// Called from a `defer`, and that placement is load-bearing: EVERY exit path, a
    /// thrown error included, hands the turn on. So a transport that dies mid-flight
    /// drains the queue through fast failures instead of stranding every parked caller
    /// forever — they park BEFORE `send`, so no deadline would rescue them. Converting
    /// this to an explicit call on the success path turns `close()` mid-flight into a
    /// permanent hang. `closeMidFlightDrainsParkedCallers` is the test that says so.
    private func endTurn() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// `initialize`, then the `notifications/initialized` the spec requires before any other request.
    private func handshakeIfNeeded() async throws {
        guard !handshaken else { return }
        _ = try await send(
            method: .initialize,
            params: .object([
                "protocolVersion": .string(revision.rawValue),
                "capabilities": .object([:]),
                "clientInfo": .object(["name": .string("SwiftMCPClient"), "version": .string("1")]),
            ]),
            within: timeouts.handshake)
        try write(try codec.encode(JSONRPCNotification(method: MCPMethod.initialized.rawValue)))
        handshaken = true
        logger.debug("stdio client '\(id)' initialised at \(revision.rawValue)")
    }

    /// Writes one request and reads lines until the reply carrying its id arrives.
    private func send(
        method: MCPMethod, params: JSONValue?, within limit: Duration
    ) async throws -> [String: JSONValue] {
        guard transport.isAlive else {
            throw MCPStdioClientError.notRunning(server: id, stderrTail: transport.diagnosticTail)
        }
        let id = nextRequestID
        nextRequestID += 1
        try write(try codec.encode(JSONRPCRequest(id: .int(id), method: method.rawValue, params: params)))
        return try await awaitReply(to: id, method: method.rawValue, within: limit)
    }

    /// Reads until the reply with `id` arrives, stepping over everything else the server says.
    ///
    /// A server's stdout is not only its answers: notifications, progress and — from servers that log to the wrong
    /// stream — plain banner text all arrive here. Matching on the id rather than taking the next line is what keeps
    /// a chatty server from desynchronising the conversation, which is the failure that looks like a wrong answer
    /// rather than a broken one.
    private func awaitReply(
        to id: Int, method: String, within limit: Duration
    ) async throws -> [String: JSONValue] {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else {
                throw MCPStdioClientError.timedOut(
                    server: self.id, method: method, after: limit, stderrTail: transport.diagnosticTail)
            }
            switch await transport.nextLine(within: remaining) {
            case .timedOut:
                throw MCPStdioClientError.timedOut(
                    server: self.id, method: method, after: limit, stderrTail: transport.diagnosticTail)
            case .closed:
                throw MCPStdioClientError.outputEnded(
                    server: self.id, method: method, stderrTail: transport.diagnosticTail)
            case .line(let data):
                guard let response = try? codec.decode(JSONRPCResponse.self, from: data) else {
                    logger.trace("stdio client '\(self.id)' stepped over a non-JSON-RPC line")
                    continue
                }
                guard response.id == .int(id) else { continue }
                if let failure = response.error {
                    throw MCPStdioClientError.serverError(
                        server: self.id, method: method, code: failure.code, message: failure.message)
                }
                guard let result = response.result?.objectValue else {
                    throw MCPStdioClientError.malformedReply(
                        server: self.id, method: method, detail: "the reply carries neither a result object nor an error")
                }
                return result
            }
        }
    }

    /// Writes one JSON-RPC message as a line.
    private func write(_ payload: Data) throws {
        var line = payload
        line.append(UInt8(ascii: "\n"))
        do {
            try transport.send(line)
        } catch {
            throw MCPStdioClientError.notRunning(server: id, stderrTail: transport.diagnosticTail)
        }
    }
}

#if os(macOS) || os(Linux)
extension MCPStdioToolClient {

    /// Starts `command` as a child and speaks to it.
    ///
    /// - Parameters:
    ///   - id: what this server is called in a refusal and in a loop's routing table.
    ///   - command: the server's executable path.
    ///   - arguments: its arguments, such as `mcp-serve`.
    public static func launching(
        id: String,
        command: String,
        arguments: [String] = [],
        revision: MCPProtocolRevision = .v2025_06_18,
        timeouts: Timeouts = Timeouts(),
        logger: Logger = Logger(label: "swiftmcp.client.stdio")
    ) async throws -> MCPStdioToolClient {
        let child = try await MCPChildProcess.launch(
            path: command, arguments: arguments, label: id, logger: logger)
        return MCPStdioToolClient(
            id: id, transport: child, revision: revision, timeouts: timeouts, logger: logger)
    }
}
#endif
