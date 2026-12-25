import struct CoreKit.DoctorFinding
import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Logging

// MARK: - MCPContext

/// Contextual information available to every tool handler during invocation.
/// Injected by MCPServer at dispatch time; tools access it but do not create it.
public struct MCPContext: Sendable {
    /// Logger scoped to this request. Use for tool-level diagnostics.
    public let logger: Logger
    /// Monotonically increasing request count from the server.
    public let requestNumber: Int
    /// The raw request ID for correlation.
    public let requestId: JSONRPCId?
    /// How a typed tool's answer is written as text, unless the tool chooses its own.
    public let outputRenderer: any MCPOutputRendering

    public init(
        logger: Logger, requestNumber: Int, requestId: JSONRPCId?,
        outputRenderer: any MCPOutputRendering = CompactJSONOutput()
    ) {
        self.logger = logger
        self.requestNumber = requestNumber
        self.requestId = requestId
        self.outputRenderer = outputRenderer
    }
}

// MARK: - MCPTool protocol

/// A single callable MCP tool. Conform structs or classes to this protocol.
///
/// Design notes:
/// - `inputSchema` uses the manual JSONValue dict approach (same as ShikkiMCP tools).
///   Codable-based auto-generation is deferred (see §7 in spec — complex, adds 20%+ code).
///   Implementors supply the schema as a JSONValue literal; the server emits it verbatim
///   in `tools/list` responses.
/// - `handle` receives raw `JSONValue?` params from the wire. Tools destructure themselves.
///   This keeps the protocol surface stable even when input shapes change.
/// - Returns `JSONValue` matching the MCP `tools/call` result envelope shape.
///
/// Minimum conformance:
/// ```swift
/// struct MyTool: MCPTool {
///     static let name = "my_tool"
///     static let description = "Does something useful"
///     static let inputSchema: JSONValue = .object(["type": .string("object"), "properties": .object([:])])
///     func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
///         return ToolResultBuilder.success("done")
///     }
/// }
/// ```
public protocol MCPTool: Sendable {
    /// What a caller must be allowed to do to invoke this tool.
    ///
    /// Declared on the TYPE because it is a property of what the tool does, not of a call: a tool that only
    /// reads says so once, and everything else keeps the fail-closed default.
    static var capability: MCPToolCapability { get }

    /// The wire name of the tool (e.g. `"shiki_save_decision"`).
    static var name: String { get }
    /// Human-readable description surfaced in `tools/list`.
    static var description: String { get }
    /// ONE LINE, at most ``MCPToolSummary/maximumCharacters`` characters, for the catalogue.
    ///
    /// A server that lists summaries sends this instead of ``description``, and serves the full
    /// text through its describe tool. That is the whole saving: a catalogue costs one line per
    /// tool rather than a page, and the page is still one call away for the tool actually chosen.
    ///
    /// Empty by default so an existing tool keeps compiling; ``doctor()`` reports the omission
    /// rather than a build break, because a server with fifty tools adopts this one tool at a
    /// time and a compile error would force all fifty into one commit.
    static var summary: String { get }
    /// JSON Schema for the tool's input parameters. Use `.object([...])` literals.
    /// See `ToolResultBuilder` for the standard result shapes.
    static var inputSchema: JSONValue { get }
    /// Handle a `tools/call` invocation. Params are the raw `arguments` value from the wire.
    /// Throw to emit a JSON-RPC error response (the server stays alive).
    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue

    /// What is wrong with the tool, as findings: an empty array means it passed. Throwing is recorded as a critical
    /// finding, never dropped. Reports nothing by default.
    func doctor() async throws -> [DoctorFinding]

    /// Called once, after the server stopped answering, in the reverse order of registration, so a tool releases what it holds. Does nothing by default.
    func teardown() async
}

extension MCPTool {
    public static var summary: String { "" }

    public func doctor() async throws -> [DoctorFinding] { [] }

    public func teardown() async {}
}

/// The rule a listed summary obeys, in one place so the protocol, the doctor check and the
/// ratchet cannot disagree about it.
public enum MCPToolSummary {
    /// BR-TN-09's budget: a catalogue line a model reads at a glance.
    public static let maximumCharacters = 120

    /// What is wrong with `summary` for a tool named `name`, or nil when it passes.
    ///
    /// Three ways to fail, kept distinct because the remedy differs: absent (write one), too
    /// long (shorten it), and multi-line (a catalogue column cannot hold a paragraph).
    public static func problem(summary: String, name: String) -> String? {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "\(name) has no summary: tools/list cannot be cheap until every tool has one line"
        }
        if trimmed.count > maximumCharacters {
            return "\(name) summary is \(trimmed.count) characters, over the \(maximumCharacters) allowed"
        }
        if trimmed.contains("\n") {
            return "\(name) summary is more than one line"
        }
        return nil
    }
}

// MARK: - MCPToolDefinition (type-erased registration entry)

/// Internal type-erased record stored in MCPServer's registry.
/// Not public — consumers work through MCPTool conformance.
public struct MCPToolEntry: Sendable {
    public let name: String
    public let description: String
    /// The one-line catalogue form; empty when the tool has not declared one.
    public let summary: String
    public let inputSchema: JSONValue
    public let handler: @Sendable (JSONValue?, MCPContext) async throws -> JSONValue
    public let doctor: @Sendable () async throws -> [DoctorFinding]
    public let teardown: @Sendable () async -> Void

    public init(tool: some MCPTool) {
        let toolType = type(of: tool)
        self.name = toolType.name
        self.description = toolType.description
        self.summary = toolType.summary
        self.inputSchema = toolType.inputSchema
        // Capture the tool instance in the closure for its lifetime.
        self.handler = { params, ctx in
            try await tool.handle(params, context: ctx)
        }
        self.doctor = { try await tool.doctor() }
        self.teardown = { await tool.teardown() }
    }
}

// MARK: - ToolResultBuilder

/// Standard MCP content-envelope builders.
/// Tools return `.success(...)` or `.error(...)` from `handle(_:context:)`.
/// The format matches the ShikkiMCP wire format exactly for backward compatibility.
public enum ToolResultBuilder: Sendable {

    /// Emit a successful text result. Optionally attach structured data (pretty-printed JSON).
    public static func success(_ message: String, data: JSONValue? = nil) -> JSONValue {
        var text = message
        if let data = data {
            let encoder = JSONCodec(flavour: .humanReadable)
            if let jsonData = try? encoder.encode(data),
               let jsonString = String(data: jsonData, encoding: .utf8) {
                text += "\n\(jsonString)"
            }
        }
        return .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text),
                ]),
            ]),
        ])
    }

    /// Emit an error result. The server stays alive; this is a tool-level error, not a JSON-RPC error.
    public static func error(_ message: String) -> JSONValue {
        .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(message),
                ]),
            ]),
            "isError": .bool(true),
        ])
    }
}

extension MCPTool {
    /// Fail-closed: a tool that does not declare its capability is treated as a writer.
    public static var capability: MCPToolCapability { .unannotated }
}
