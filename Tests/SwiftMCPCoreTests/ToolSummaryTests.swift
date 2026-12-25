import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Testing

@testable import SwiftMCPCore

// MARK: - Fixtures

private struct SummarisedTool: MCPTool {
    static let name = "summarised"
    static let summary = "One line, well under the budget."
    static let description = "A much longer description, the kind a catalogue should not carry."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success("ok")
    }
}

private struct BareTool: MCPTool {
    static let name = "bare"
    static let description = "Declares no summary at all."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success("ok")
    }
}

// MARK: - The summary rule

@Suite("Tool summary — one line a catalogue can afford")
struct ToolSummaryTests {

    @Test("a tool that declares none is reported, and the reason names the tool")
    func absentSummaryIsAProblem() {
        #expect(BareTool.summary.isEmpty)
        let problem = MCPToolSummary.problem(summary: BareTool.summary, name: BareTool.name)
        #expect(problem != nil)
        #expect(problem?.contains("bare") == true)
    }

    @Test("a one-line summary inside the budget passes")
    func goodSummaryPasses() {
        #expect(MCPToolSummary.problem(summary: SummarisedTool.summary, name: "t") == nil)
    }

    @Test("over the budget is refused, and the message gives both numbers")
    func tooLongIsRefused() {
        let long = String(repeating: "x", count: MCPToolSummary.maximumCharacters + 1)
        let problem = MCPToolSummary.problem(summary: long, name: "t")
        #expect(problem?.contains("\(MCPToolSummary.maximumCharacters + 1)") == true)
        #expect(problem?.contains("\(MCPToolSummary.maximumCharacters)") == true)
    }

    @Test("exactly at the budget is allowed — the limit is inclusive")
    func theLimitIsInclusive() {
        let exact = String(repeating: "x", count: MCPToolSummary.maximumCharacters)
        #expect(MCPToolSummary.problem(summary: exact, name: "t") == nil)
    }

    @Test("a summary of several lines is refused: a catalogue column holds one")
    func multiLineIsRefused() {
        let problem = MCPToolSummary.problem(summary: "first\nsecond", name: "t")
        #expect(problem?.contains("one line") == true)
    }

    @Test("whitespace only counts as absent, not as a summary that happens to be short")
    func whitespaceIsAbsent() {
        let problem = MCPToolSummary.problem(summary: "   \n  ", name: "t")
        #expect(problem?.contains("no summary") == true)
    }

    // MARK: Descriptor

    @Test("the descriptor carries the summary beside the full description, not instead of it")
    func descriptorCarriesBoth() {
        let descriptor = MCPToolDescriptor(SummarisedTool.self)
        #expect(descriptor.summary == SummarisedTool.summary)
        #expect(descriptor.description == SummarisedTool.description)
    }

    @Test("`listed` swaps the summary into the description — that IS the saving")
    func listedSubstitutes() {
        let listed = MCPToolDescriptor(SummarisedTool.self).listed
        #expect(listed.description == SummarisedTool.summary)
        #expect(listed.summary == SummarisedTool.summary)
    }

    @Test("`listed` on a tool with no summary keeps the full description, never blanks it")
    func listedFallsBackRatherThanBlanking() {
        let listed = MCPToolDescriptor(BareTool.self).listed
        #expect(listed.description == BareTool.description)
        #expect(!listed.description.isEmpty)
    }

    @Test("the summary is NOT on the wire: tools/list keeps its three MCP keys")
    func theWireShapeIsUnchanged() {
        let json = MCPToolDescriptor(SummarisedTool.self).jsonValue
        #expect(json.objectValue?.keys.sorted() == ["description", "inputSchema", "name"])
    }

    @Test("nor in the Codable form, which other repos compare byte for byte")
    func theCodableShapeIsUnchanged() throws {
        let data = try JSONCodec().encode(MCPToolDescriptor(SummarisedTool.self))
        let decoded = try JSONCodec().decode(JSONValue.self, from: data)
        #expect(decoded.objectValue?["summary"] == nil)
        #expect(decoded.objectValue?["description"] != nil)
    }

    @Test("the type-erased entry carries the summary too, or the server could not read it")
    func entryCarriesSummary() {
        #expect(MCPToolEntry(tool: SummarisedTool()).summary == SummarisedTool.summary)
        #expect(MCPToolEntry(tool: BareTool()).summary.isEmpty)
    }
}
