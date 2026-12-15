import enum CoreKit.JSONValue
import Foundation

// MARK: - MCPToolClient

/// One MCP server as a consumer sees it: who it is, what it exports, and how to run one of its tools.
///
/// The consumer side of the wire. A live implementation (stdio child process, HTTP) lives in the client
/// target; a consumer such as a tool loop takes any `MCPToolClient` by injection and never names a transport.
public protocol MCPToolClient: Sendable {

    /// Which server this is. It travels with every tool a consumer binds, so a refusal names the server that owns the call.
    var id: String { get }

    /// The tools this server exports.
    func listTools() async throws -> [MCPToolDescriptor]

    /// One exported tool by name, or `nil` when the server does not export it.
    func describe(tool name: String) async throws -> MCPToolDescriptor?

    /// Runs one tool. `arguments` is the raw `arguments` value of `tools/call`; the result is the `tools/call` result envelope.
    func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue
}

extension MCPToolClient {

    /// Describes a tool by searching the list, for clients with no cheaper route.
    public func describe(tool name: String) async throws -> MCPToolDescriptor? {
        try await listTools().first { $0.name == name }
    }
}

// MARK: - MCPToolClientError

public enum MCPToolClientError: Error, Equatable, Sendable {
    /// The client exports no tool with this name.
    case noSuchTool(String)
}

// MARK: - NoopMCPToolClient

/// A client that exports nothing. The injected default where a consumer has no MCP server to talk to: asking it
/// for tools answers an empty list, and running a tool is refused by name, never silently succeeded.
public struct NoopMCPToolClient: MCPToolClient {

    public let id: String

    public init(id: String = "noop") {
        self.id = id
    }

    public func listTools() async throws -> [MCPToolDescriptor] { [] }

    public func describe(tool name: String) async throws -> MCPToolDescriptor? { nil }

    public func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        throw MCPToolClientError.noSuchTool(name)
    }
}
