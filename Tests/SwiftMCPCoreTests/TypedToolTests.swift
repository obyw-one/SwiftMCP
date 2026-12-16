import enum CoreKit.JSONValue
import Foundation
import Logging
import Testing

@testable import SwiftMCPCore

private enum Mode: String, Codable, CaseIterable, Sendable {
    case fast
    case careful
}

private struct Window: Codable, Sendable {
    let from: Int
    let to: Int?
}

private struct SearchInput: Codable, Sendable {
    let query: String
    let limit: Int?
    let exact: Bool
    let ratio: Double?
    let tags: [String]
    let mode: Mode
    let window: Window
    let labels: [String: Int]?
    let extra: JSONValue?
}

private struct SearchOutput: Codable, Sendable {
    let hits: [String]
    let count: Int
}

private struct SearchTool: TypedMCPTool {
    static let name = "search"
    static let description = "Search."
    static let argumentDescriptions = ["query": "What to look for."]

    func run(_ input: SearchInput, context _: MCPContext) async throws -> TypedToolReply<SearchOutput> {
        TypedToolReply(
            summary: "found \(input.tags.count)", output: SearchOutput(hits: input.tags, count: input.limit ?? 10))
    }
}

private let context = MCPContext(logger: Logger(label: "test"), requestNumber: 0, requestId: nil)

@Suite("TypedMCPTool: the schema comes from the model, the call is held to it")
struct TypedToolTests {
    private let schema = SearchTool.inputSchema

    @Test("every property is typed from the model, and only the non-optional ones are required")
    func schemaFromTheModel() throws {
        let properties = try #require(schema["properties"]?.objectValue)
        #expect(schema["type"]?.stringValue == "object")
        #expect(properties["query"]?["type"]?.stringValue == "string")
        #expect(properties["limit"]?["type"]?.stringValue == "integer")
        #expect(properties["exact"]?["type"]?.stringValue == "boolean")
        #expect(properties["ratio"]?["type"]?.stringValue == "number")
        #expect(properties["tags"]?["type"]?.stringValue == "array")
        #expect(properties["tags"]?["items"]?["type"]?.stringValue == "string")
        #expect(properties["labels"]?["additionalProperties"]?["type"]?.stringValue == "integer")
        #expect(properties["extra"] == .object([:]), "an any-JSON field declares no type")
        let required = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        #expect(required == ["query", "exact", "tags", "mode", "window"])
    }

    @Test("a described argument carries its description in the derived schema, and an undescribed one stays bare")
    func descriptions() {
        #expect(schema["properties"]?["query"]?["description"]?.stringValue == "What to look for.")
        #expect(schema["properties"]?["limit"]?["description"] == nil)
    }

    @Test("an enum lists its cases, and a nested model carries its own required fields")
    func enumAndNested() throws {
        #expect(schema["properties"]?["mode"]?["enum"]?.arrayValue?.compactMap(\.stringValue) == ["fast", "careful"])
        let window = try #require(schema["properties"]?["window"])
        #expect(window["type"]?.stringValue == "object")
        #expect(window["required"]?.arrayValue?.compactMap(\.stringValue) == ["from"])
        #expect(window["properties"]?["to"]?["type"]?.stringValue == "integer")
    }

    @Test("a model with no field is an object with no property")
    func emptyModel() {
        struct Nothing: Decodable, Sendable {}
        #expect(ToolSchemaProbe.schema(for: Nothing.self) == .object(["type": .string("object"), "properties": .object([:])]))
    }

    private let valid: JSONValue = .object([
        "query": .string("q"), "exact": .bool(true), "tags": .array([.string("a"), .string("b")]),
        "mode": .string("fast"), "window": .object(["from": .integer(1)]),
    ])

    @Test("a well-formed call runs, and the answer carries the output as structured content with its disposition")
    func runsAndAnswers() async throws {
        let reply = try await SearchTool().handle(valid, context: context)

        #expect(reply["isError"]?.boolValue == false)
        #expect(reply["structuredContent"]?["hits"]?.arrayValue?.compactMap(\.stringValue) == ["a", "b"])
        #expect(reply["structuredContent"]?["count"]?.intValue == 10)
        #expect(reply["content"]?.arrayValue?.first?["text"]?.stringValue?.hasPrefix("found 2") == true)
        #expect(reply["_meta"]?["mcp/disposition"]?["disposition"]?.stringValue == "satisfied")
    }

    @Test("an unknown argument, a missing one and a wrong type are refused before the tool runs")
    func strictArguments() async throws {
        let window: JSONValue = .object(["from": .integer(1)])
        let cases: [(label: String, arguments: JSONValue)] = [
            (
                "unknown",
                .object([
                    "query": .string("q"), "exact": .bool(true), "tags": .array([]), "mode": .string("fast"),
                    "window": window, "typo": .integer(1),
                ])
            ),
            ("missing", .object(["query": .string("q")])),
            (
                "wrong type",
                .object([
                    "query": .integer(3), "exact": .bool(true), "tags": .array([]), "mode": .string("fast"),
                    "window": window,
                ])
            ),
            (
                "outside the enum",
                .object([
                    "query": .string("q"), "exact": .bool(true), "tags": .array([]), "mode": .string("slow"),
                    "window": window,
                ])
            ),
        ]
        for (label, bad) in cases {
            let reply = try await SearchTool().handle(bad, context: context)
            #expect(reply["isError"]?.boolValue == true, "\(label)")
            let meta = try #require(reply["_meta"]?["mcp/disposition"], "\(label)")
            #expect(meta["disposition"]?.stringValue == "refused" && meta["ran"]?.boolValue == false, "\(label)")
        }
    }
}
