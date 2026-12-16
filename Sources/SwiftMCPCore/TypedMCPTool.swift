import enum CoreKit.JSONValue
import Foundation

// MARK: - TypedToolReply

/// What a typed tool answers: the line a person reads and the model a client parses.
public struct TypedToolReply<Output: Encodable & Sendable>: Sendable {
    public let summary: String
    public let output: Output

    public init(summary: String, output: Output) {
        self.summary = summary
        self.output = output
    }
}

// MARK: - TypedMCPTool

/// A tool declared by its models: `Input` is what a call must decode into, `Output` what the tool answers.
///
/// The input schema is derived from `Input` (``ToolSchemaProbe``), a call is held to it before the tool runs, and the
/// answer carries the output as `structuredContent` beside the text, with the call's disposition in `_meta`. A tool
/// that declares its models this way has no second description of them to keep in step.
public protocol TypedMCPTool: MCPTool {
    associatedtype Input: Decodable & Sendable
    associatedtype Output: Encodable & Sendable

    func run(_ input: Input, context: MCPContext) async throws -> TypedToolReply<Output>
}

extension TypedMCPTool {
    public static var inputSchema: JSONValue { ToolSchemaProbe.schema(for: Input.self) }

    public func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        let problems = ToolArgumentCheck.problems(arguments: params, schema: Self.inputSchema)
        guard problems.isEmpty else { return refusal(problems.joined(separator: "; ")) }
        let input: Input
        do {
            let data = try JSONEncoder.mcp.encode(params ?? .object([:]))
            input = try JSONDecoder.mcp.decode(Input.self, from: data)
        } catch {
            return refusal("the arguments do not decode into \(Input.self): \(error)")
        }
        let reply = try await run(input, context: context)
        let output = try JSONDecoder.mcp.decode(JSONValue.self, from: try JSONEncoder.mcp.encode(reply.output))
        var envelope = ToolResultBuilder.success(reply.summary, data: output).objectValue ?? [:]
        envelope["structuredContent"] = output
        return DispositionReport(disposition: .satisfied, tool: Self.name, ran: true).attached(to: .object(envelope))
    }

    private func refusal(_ reason: String) -> JSONValue {
        DispositionReport(disposition: .refused, tool: Self.name, ran: false, reason: reason).attached()
    }
}
