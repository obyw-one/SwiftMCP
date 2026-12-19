import enum CoreKit.JSONValue
import Foundation

// MARK: - The typed door

extension MCPToolClient {

    /// Calls `tool` with its typed input and answers its typed output, through whichever client this is.
    ///
    /// The transport is the client's business: an in-process registry, a child process over stdio and an HTTP
    /// server all take the same contract and answer the same model, so a consumer written against one is not
    /// rewritten for the next.
    ///
    /// - Throws: ``MCPToolCallError``. An input that cannot be encoded is refused before anything is sent, an
    ///   `isError` answer throws the tool's own message instead of being decoded, and an answer that is not the
    ///   contract's output names the field that disagrees. Transport failures are the client's own errors,
    ///   unchanged.
    public func call<Tool: MCPToolContract>(_ tool: Tool.Type, _ input: Tool.Input) async throws -> Tool.Output {
        let arguments: JSONValue = try Tool.arguments(input)
        let answer = try await call(tool: Tool.toolName, arguments: arguments)
        return try Tool.output(from: answer)
    }

    /// Calls a contract that takes no argument.
    public func call<Tool: MCPToolContract>(_ tool: Tool.Type) async throws -> Tool.Output
        where Tool.Input == MCPNoInput {
        try await call(tool, MCPNoInput())
    }
}
