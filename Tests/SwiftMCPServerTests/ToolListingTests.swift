import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Logging
import Testing

@testable import SwiftMCPCore
@testable import SwiftMCPServer

private struct BulkyTool: MCPTool {
    static let name = "bulky"
    static let summary = "Answers something far too large to inline."
    static let description = "Answers something far too large to inline, every time."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success("payload")
    }
}

private struct SmallTool: MCPTool {
    static let name = "small"
    static let summary = "Answers one short line."
    static let description = "Answers one short line, every time."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success("short")
    }
}

private func text(of result: JSONValue) -> String {
    result.objectValue?["content"]?.arrayValue?
        .compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n") ?? ""
}

private let context = MCPContext(
    logger: Logger(label: "test"), requestNumber: 1, requestId: .string("test"))

// MARK: - The catalogue

@Suite("Tool listing — summaries in the catalogue, the rest on describe")
struct ToolListingTests {

    private func server(_ listing: ToolListing) async throws -> MCPServer {
        let server = MCPServer(name: "t", version: "1", toolListing: listing)
        try await server.register(BulkyTool())
        try await server.register(SmallTool())
        return server
    }

    @Test("the default is unchanged: full descriptions, as every client already reads")
    func fullIsTheDefault() async throws {
        let listed = try await server(.full).descriptors()
        #expect(listed.first { $0.name == "bulky" }?.description == BulkyTool.description)
    }

    @Test("summaries mode lists the one-liner in the description field")
    func summariesModeSubstitutes() async throws {
        let listed = try await server(.summaries).descriptors()
        #expect(listed.first { $0.name == "bulky" }?.description == BulkyTool.summary)
    }

    @Test("and a summaries catalogue is smaller than a full one — the whole point")
    func summariesAreCheaper() async throws {
        let full = try await server(.full).descriptors()
        let brief = try await server(.summaries).descriptors()
        let size = { (d: [MCPToolDescriptor]) throws -> Int in
            try JSONCodec().encode(MCPToolDescriptor.toolsListResult(d)).count
        }
        #expect(try size(brief) < size(full))
    }

    @Test("the full text is still there for describe, whatever the listing mode")
    func fullDescriptorsIgnoreTheMode() async throws {
        let full = try await server(.summaries).fullDescriptors()
        #expect(full.first { $0.name == "bulky" }?.description == BulkyTool.description)
    }

    @Test("describe_tool returns the full description and the schema")
    func describeServesTheRest() async throws {
        let server = try await server(.summaries)
        let tool = DescribeToolTool { await server.fullDescriptors() }
        let result = try await tool.handle(.object(["name": .string("bulky")]), context: context)
        // WHY: this layer has no `structuredContent` — the data is pretty JSON in the text block.
        let body = text(of: result)
        let json = try #require(body.firstIndex(of: "{").map { String(body[$0...]) })
        let content = try #require(
            JSONCodec().decode(JSONValue.self, from: Data(json.utf8)).objectValue)
        #expect(content["description"] == .string(BulkyTool.description))
        #expect(content["summary"] == .string(BulkyTool.summary))
        #expect(content["inputSchema"] != nil)
    }

    @Test("describe_tool on an unknown name suggests the near misses")
    func describeSuggests() async throws {
        let server = try await server(.summaries)
        let tool = DescribeToolTool { await server.fullDescriptors() }
        let result = try await tool.handle(.object(["name": .string("bulk")]), context: context)
        #expect(result.objectValue?["isError"] == .bool(true))
        #expect(text(of: result).contains("bulky"))
    }

    @Test("doctor reports a missing summary ONLY when the server lists summaries")
    func doctorReportsOnlyWhereItMatters() async throws {
        let bare = MCPServer(name: "t", version: "1", toolListing: .summaries)
        struct NoSummary: MCPTool {
            static let name = "nosummary"
            static let description = "No summary declared."
            static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema
            func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
                ToolResultBuilder.success("ok")
            }
        }
        try await bare.register(NoSummary())
        #expect(await bare.doctor().contains { $0.message.contains("nosummary") })

        let quiet = MCPServer(name: "t", version: "1", toolListing: .full)
        try await quiet.register(NoSummary())
        #expect(await quiet.doctor().isEmpty)
    }

    @Test("a tool WITH a summary raises nothing")
    func aGoodToolIsQuiet() async throws {
        #expect(try await server(.summaries).doctor().isEmpty)
    }
}
