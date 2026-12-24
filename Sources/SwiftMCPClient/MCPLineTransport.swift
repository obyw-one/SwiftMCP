import Foundation

/// A newline-delimited, two-way channel to one MCP server.
///
/// The seam exists so the JSON-RPC conversation can be tested without spawning anything: ``MCPChildProcess`` is the
/// live conformer on the platforms that have processes, and a test drives a scripted one. It is deliberately the
/// narrowest thing a JSON-RPC client needs — write a line, await the next line, and say what the far side last
/// complained about.
public protocol MCPLineTransport: Sendable {

    /// Writes one line to the server. A closed channel throws rather than killing the process.
    func send(_ line: Data) throws

    /// The next line the server wrote, or why none came.
    func nextLine(within limit: Duration) async -> MCPLineMailbox.Reply

    /// Whether the far side is still there.
    var isAlive: Bool { get }

    /// What the server last wrote to its error channel, for a refusal that has to explain itself.
    ///
    /// A server that dies on startup — a missing binary, an unreadable config, a failed migration — says why on
    /// stderr and nothing at all on stdout, so a timeout with no diagnostic is the one failure an operator cannot act
    /// on. This is what makes the refusal readable.
    var diagnosticTail: String { get }
}

#if os(macOS) || os(Linux)
extension MCPChildProcess: MCPLineTransport {

    public func send(_ line: Data) throws { try write(line) }

    public func nextLine(within limit: Duration) async -> MCPLineMailbox.Reply {
        await replies.next(within: limit)
    }

    public var isAlive: Bool { isRunning }

    public var diagnosticTail: String { stderrTail }
}
#endif
