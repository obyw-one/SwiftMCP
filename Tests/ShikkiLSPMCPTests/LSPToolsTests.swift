import CoreKit
import Foundation
import Logging
import ShikkiLSPMCPTestSupport
import SwiftMCPCore
import Testing

@testable import ShikkiLSPMCP

@Suite("LSPTools — the language server as four MCP tools over any client")
struct LSPToolsTests {
    private let location = LSPLocation(file: "Sources/Thing.swift", line: 12, column: 5)
    private let context = MCPContext(logger: Logger(label: "test"), requestNumber: 1, requestId: nil)

    private func tool(_ name: LSPToolName, client: MockLSPClient) throws -> any MCPTool {
        try #require(LSPTools.all(client: client, projectRoot: TestPaths.projectRoot).first { type(of: $0).name == name.rawValue })
    }

    private func text(_ reply: JSONValue) -> String {
        reply["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
    }

    @Test("the four tools are named from one enum and each carries an object schema with required arguments")
    func exposesTheFourTools() {
        let tools = LSPTools.all(client: MockLSPClient(), projectRoot: TestPaths.projectRoot)
        #expect(tools.map { type(of: $0).name } == LSPToolName.allCases.map(\.rawValue))
        for tool in tools {
            #expect(type(of: tool).inputSchema["type"]?.stringValue == "object")
            #expect(type(of: tool).inputSchema["required"]?.arrayValue?.isEmpty == false)
        }
    }

    @Test("each tool answers from the language server, which boots once for the project")
    func eachToolAnswers() async throws {
        let client = MockLSPClient(
            diagnostics: [
                TestPaths.file("a.swift"): [
                    MetsukeDiagnostic(file: "a.swift", line: 3, column: 2, message: "cannot find x", severity: .error)
                ]
            ],
            hoverResult: LSPTypeInfo(type: "Int", documentation: "a count"),
            definitionResult: location,
            referencesResult: [location, LSPLocation(file: "b.swift", line: 1, column: 1)])
        let session = LSPTools.all(client: client, projectRoot: TestPaths.projectRoot)
        func call(_ name: LSPToolName, _ arguments: JSONValue) async throws -> String {
            let tool = try #require(session.first { type(of: $0).name == name.rawValue })
            return text(try await tool.handle(arguments, context: context))
        }

        #expect(try await call(.hover, .object(["file": .string(TestPaths.file("a.swift")), "line": 3, "column": 2])) == "Int\na count")
        #expect(try await call(.definition, .object(["symbol": "Thing"])) == "Sources/Thing.swift:12:5")
        #expect(
            try await call(.references, .object(["symbol": "Thing"])) == "Sources/Thing.swift:12:5\nb.swift:1:1")
        #expect(
            try await call(.diagnostics, .object(["file": .string(TestPaths.file("a.swift"))])) == "a.swift:3:2: error: cannot find x")
        #expect(await client.initializeCallCount == 1, "the server boots once, however many tools are called")
    }

    @Test("a missing argument and a language-server failure go back as the tool's result, not a crash")
    func failuresAreResults() async throws {
        let hover = try tool(.hover, client: MockLSPClient())
        let missing = try await hover.handle(.object(["file": .string(TestPaths.file("absent.swift"))]), context: context)
        #expect(missing["isError"]?.boolValue == true)
        #expect(text(missing).contains("missing required argument 'line'"))

        let definition = try tool(.definition, client: MockLSPClient(shouldThrowOnInit: true))
        let broken = try await definition.handle(.object(["symbol": "Thing"]), context: context)
        #expect(broken["isError"]?.boolValue == true)
        #expect(text(broken).contains("language server:"))
    }
}
