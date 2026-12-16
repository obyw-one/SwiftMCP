import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import SwiftMCPCore
import Testing
import ToonFormat

@testable import SwiftMCPOutput

@Suite("ToonOutput: a typed answer's text as TOON")
struct ToonOutputTests {
    private static func catalogue(_ count: Int) -> JSONValue {
        .object([
            "tools": .array(
                (0..<count).map {
                    .object(["name": .string("db.shi_tool_\($0)"), "description": .string("What tool \($0) is for")])
                }),
            "count": .integer(Int64(count)),
        ])
    }

    @Test("a list of uniform objects is written once as a table, not as a repeated key per row")
    func tabular() throws {
        let text = try ToonOutput().text(summary: "Found 3", output: Self.catalogue(3))
        let lines = text.split(separator: "\n").map(String.init)

        #expect(lines.first == "Found 3")
        #expect(text.contains("tools[3]{description,name}:"), "the header names the columns once")
        #expect(text.contains("count: 3"))
        #expect(!text.contains("\"name\""), "no JSON key is repeated per row")
    }

    @Test("TOON is smaller than the compact JSON the default writes, which is smaller than the pretty JSON it replaced")
    func smaller() throws {
        let output = Self.catalogue(20)
        let toon = try ToonOutput().text(summary: "", output: output)
        let compact = try CompactJSONOutput().text(summary: "", output: output)
        let pretty = String(decoding: try JSONCodec(flavour: .humanReadable).encode(output), as: UTF8.self)

        #expect(toon.utf8.count < compact.utf8.count)
        #expect(compact.utf8.count < pretty.utf8.count)
    }

    @Test("the TOON text decodes back to the value it was written from")
    func lossless() throws {
        let output = JSONValue.object([
            "id": .string("p-1"), "ok": .bool(true), "ratio": .double(0.5), "n": .integer(7), "none": .null,
            "nested": .object(["a": .array([.integer(1), .integer(2)]), "b": .string("x: y, z")]),
        ])
        let text = try ToonOutput().text(summary: "", output: output)
        let decoded = try TOONDecoder().decode(TOONValue.self, from: Data(text.utf8))
        #expect(decoded == ToonOutput.toonValue(for: output))
    }

    @Test("a typed tool answers in TOON when the server is given the renderer, and its structuredContent is still the payload")
    func inAnAnswer() async throws {
        let tool = CatalogueTool()
        let context = MCPContext(
            logger: .init(label: "test"), requestNumber: 0, requestId: nil, outputRenderer: ToonOutput())
        let reply = try await tool.handle(.object([:]), context: context)
        let text = try #require(reply["content"]?.arrayValue?.first?["text"]?.stringValue)

        #expect(text.contains("tools[2]{description,name}:"))
        #expect(reply["structuredContent"]?["tools"]?.arrayValue?.count == 2)
    }
}

private struct CatalogueOutput: Encodable, Sendable {
    struct Entry: Encodable, Sendable {
        let name: String
        let description: String
    }

    let tools: [Entry]
}

private struct CatalogueTool: TypedMCPTool {
    static let name = "catalogue"
    static let description = "Lists tools."

    func run(_ input: MCPNoInput, context _: MCPContext) async throws -> TypedToolReply<CatalogueOutput> {
        TypedToolReply(
            summary: "Found 2",
            output: CatalogueOutput(tools: [.init(name: "a", description: "first"), .init(name: "b", description: "second")]))
    }
}
