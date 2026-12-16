import enum CoreKit.JSONValue
import Foundation
import Logging
import Testing

@testable import SwiftMCPCore

private struct Answer: Encodable, Sendable { let id: String }

private struct Plain: TypedMCPTool {
    static let name = "plain"
    static let description = "Answers."

    func run(_ input: MCPNoInput, context _: MCPContext) async throws -> TypedToolReply<Answer> {
        TypedToolReply(summary: "done", output: Answer(id: "p1"))
    }
}

private struct Quiet: TypedMCPTool {
    static let name = "quiet"
    static let description = "Answers in a summary."
    static var outputRenderer: (any MCPOutputRendering)? { SummaryOnlyOutput() }

    func run(_ input: MCPNoInput, context _: MCPContext) async throws -> TypedToolReply<Answer> {
        TypedToolReply(summary: "done", output: Answer(id: "p1"))
    }
}

@Suite("MCPOutputRendering: the text of a typed answer, chosen per server or per tool")
struct OutputRenderingTests {
    private func text(_ tool: some TypedMCPTool, _ renderer: any MCPOutputRendering) async throws -> String {
        let context = MCPContext(logger: Logger(label: "test"), requestNumber: 0, requestId: nil, outputRenderer: renderer)
        let reply = try await tool.handle(.object([:]), context: context)
        return try #require(reply["content"]?.arrayValue?.first?["text"]?.stringValue)
    }

    @Test("with no choice made the text is the summary and the compact JSON")
    func defaultIsCompact() async throws {
        #expect(try await text(Plain(), CompactJSONOutput()) == "done\n{\"id\":\"p1\"}")
    }

    @Test("the server's renderer decides the text of a tool that makes no choice")
    func serverChooses() async throws {
        #expect(try await text(Plain(), SummaryOnlyOutput()) == "done")
    }

    @Test("a tool's own renderer wins over the server's")
    func toolChooses() async throws {
        #expect(try await text(Quiet(), CompactJSONOutput()) == "done")
    }

    @Test("a renderer that fails on an answer falls back to compact JSON, and the structured content is untouched")
    func failingRendererFallsBack() async throws {
        struct Failing: MCPOutputRendering, Error {
            func text(summary: String, output: JSONValue) throws -> String { throw self }
        }
        let context = MCPContext(logger: Logger(label: "test"), requestNumber: 0, requestId: nil, outputRenderer: Failing())
        let reply = try await Plain().handle(.object([:]), context: context)

        #expect(reply["content"]?.arrayValue?.first?["text"]?.stringValue == "done\n{\"id\":\"p1\"}")
        #expect(reply["structuredContent"]?["id"]?.stringValue == "p1")
        #expect(reply["isError"]?.boolValue != true)
    }
}
