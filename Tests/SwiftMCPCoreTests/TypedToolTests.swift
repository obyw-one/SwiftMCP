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

private struct SearchInput: MCPToolInput {
    let query: String
    let limit: Int?
    let exact: Bool
    let ratio: Double?
    let tags: [String]
    let mode: Mode
    let window: Window
    let labels: [String: Int]?
    let extra: JSONValue?

    enum CodingKeys: String, CodingKey, MCPToolArgument {
        case query, limit, exact, ratio, tags, mode, window, labels, extra

        var help: String {
            switch self {
            case .query: "What to look for."
            case .limit: ""
            case .exact: "Whether to match exactly."
            case .ratio: "How close a match must be."
            case .tags: "Tags to match."
            case .mode: "How careful to be."
            case .window: "The range to look in."
            case .labels: "Counts by label."
            case .extra: "Anything else."
            }
        }
    }
}

private struct SearchOutput: Codable, Sendable {
    let hits: [String]
    let count: Int
}

private struct SearchTool: TypedMCPTool {
    static let name = "search"
    static let description = "Search."

    func run(_ input: SearchInput, context _: MCPContext) async throws -> TypedToolReply<SearchOutput> {
        TypedToolReply(
            summary: "found \(input.tags.count)", output: SearchOutput(hits: input.tags, count: input.limit ?? 10))
    }
}

private struct DriftInput: MCPToolInput {
    let seen: String

    enum CodingKeys: String, CodingKey, MCPToolArgument {
        case seen, ghost

        var help: String {
            switch self {
            case .seen: ""
            case .ghost: "Declared, never decoded."
            }
        }
    }

    init(from decoder: any Decoder) throws {
        seen = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .seen)
    }
}

private struct DriftTool: TypedMCPTool {
    static let name = "drift"
    static let description = "Declares an argument it never decodes."

    func run(_ input: DriftInput, context _: MCPContext) async throws -> TypedToolReply<SearchOutput> {
        TypedToolReply(summary: "", output: SearchOutput(hits: [], count: 0))
    }
}

private struct NothingTool: TypedMCPTool {
    static let name = "nothing"
    static let description = "Takes no argument."

    func run(_ input: MCPNoInput, context _: MCPContext) async throws -> TypedToolReply<SearchOutput> {
        TypedToolReply(summary: "ok", output: SearchOutput(hits: [], count: 0))
    }
}

private struct ListTool: TypedMCPTool {
    static let name = "list"
    static let description = "Answers with a list."

    func run(_ input: MCPNoInput, context _: MCPContext) async throws -> TypedToolReply<[String]> {
        TypedToolReply(summary: "2 items", output: ["a", "b"])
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
        #expect(properties["extra"]?["type"] == nil, "an any-JSON field declares no type")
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

    @Test("the text content is the summary and the output's compact form on one line, not the output pretty-printed")
    func textIsCompact() async throws {
        let reply = try await SearchTool().handle(valid, context: context)
        let text = try #require(reply["content"]?.arrayValue?.first?["text"]?.stringValue)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

        #expect(lines.count == 2, "a summary line and one line of compact JSON, no indentation")
        #expect(lines.first == "found 2")
        #expect(lines.last == #"{"count":10,"hits":["a","b"]}"#)
        #expect(reply["structuredContent"]?["count"]?.intValue == 10)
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

    @Test("the doctor of a typed tool names an argument that is declared and never decoded, and one with no help")
    func doctorFindings() async throws {
        let findings = try await DriftTool().doctor()
        #expect(findings.contains { $0.severity == .crit && $0.message.contains("'ghost'") })
        #expect(findings.contains { $0.severity == .warn && $0.message.contains("'seen'") })
        let searchFindings = try await SearchTool().doctor()
        #expect(searchFindings.map(\.severity) == [.warn], "only the argument with no help is reported")
        #expect(searchFindings.first?.message.contains("'limit'") == true)
    }

    @Test("a tool with no argument has a schema with no property and no finding")
    func noInput() async throws {
        // WHY: written even when empty, so a client can tell "nothing required" from "unsaid".
        #expect(
            NothingTool.inputSchema == .object([
                "type": .string("object"),
                "properties": .object([:]),
                "required": .array([]),
            ]))
        #expect(try await NothingTool().doctor().isEmpty)
        let reply = try await NothingTool().handle(.object([:]), context: context)
        #expect(reply["isError"]?.boolValue == false)
    }

    @Test("an output that is not an object stays in the text alone, because structuredContent is an object")
    func listOutputHasNoStructuredContent() async throws {
        let reply = try await ListTool().handle(.object([:]), context: context)

        #expect(reply["structuredContent"] == nil)
        #expect(reply["content"]?.arrayValue?.first?["text"]?.stringValue == "2 items\n[\"a\",\"b\"]")
        #expect(reply["isError"]?.boolValue != true)
    }
}

// MARK: - DerivedSchema (spec 79ab96de W8)

/// An input with a bound a `Decodable` cannot express and a rule relating two arguments.
private struct BoundedInput: MCPToolInput, MCPArgumentConstraining, MCPSchemaRefining {
    let reason: String
    let leaseSeconds: Int?

    enum CodingKeys: String, MCPToolArgument, CodingKey, CaseIterable {
        case reason
        case leaseSeconds = "lease_seconds"

        var help: String {
            switch self {
            case .reason: "why the wave was released"
            case .leaseSeconds: "how long the claim lasts"
            }
        }
    }

    static let argumentConstraints: [String: [String: JSONValue]] = [
        "reason": ["minLength": .integer(1)],
        "lease_seconds": ["minimum": .integer(30), "maximum": .integer(86400)],
    ]

    static let schemaRefinements: [String: JSONValue] = [
        "anyOf": .array([
            .object(["required": .array([.string("reason")])]),
            .object(["required": .array([.string("lease_seconds")])]),
        ]),
    ]
}

private struct PlainInput: MCPToolInput {
    let text: String
    enum CodingKeys: String, MCPToolArgument, CodingKey, CaseIterable {
        case text
        var help: String { "the text to echo" }
    }
}

private struct NestedInput: MCPToolInput, MCPNestedArgumentSchemas {
    let window: Window
    let label: String

    enum CodingKeys: String, MCPToolArgument, CodingKey, CaseIterable {
        case window
        case label

        var help: String {
            switch self {
            case .window: "the time window to search"
            case .label: "a name for the run"
            }
        }
    }

    static let nestedArgumentSchemas: [String: JSONValue] = [
        "window": .object([
            "type": .string("object"),
            "properties": .object([
                "start": .object(["type": .string("string")]),
                "end": .object(["type": .string("string")]),
            ]),
        ]),
    ]
}

@Suite("Derived schema")
struct DerivedSchemaTests {

    @Test("a nested argument schema replaces the property it describes")
    func nestedSchemaReachesItsProperty() throws {
        let schema = NestedInput.derivedSchema
        let window = try #require(schema[SchemaKeyword.properties]?["window"]?.objectValue)
        let nested = try #require(window[SchemaKeyword.properties]?.objectValue)
        #expect(nested["start"]?["type"]?.stringValue == "string")
        #expect(nested["end"]?["type"]?.stringValue == "string")
    }

    @Test("a nested argument schema leaves its sibling properties intact")
    func nestedSchemaKeepsSiblings() throws {
        let schema = NestedInput.derivedSchema
        let label = try #require(schema[SchemaKeyword.properties]?["label"]?.objectValue)
        #expect(label[SchemaKeyword.description]?.stringValue == "a name for the run")
    }

    @Test("a contract derives its schema without being a tool")
    func contractDerivesWithoutBeingATool() throws {
        let schema = PlainInput.derivedSchema
        let text = try #require(schema[SchemaKeyword.properties]?[ "text"]?.objectValue)
        #expect(text[SchemaKeyword.description]?.stringValue == "the text to echo")
    }

    @Test("a declared bound reaches the property it bounds")
    func boundsReachTheirProperty() throws {
        let properties = try #require(BoundedInput.derivedSchema[SchemaKeyword.properties]?.objectValue)
        #expect(try #require(properties["reason"]?.objectValue)["minLength"] == .integer(1))
        let lease = try #require(properties["lease_seconds"]?.objectValue)
        #expect(lease["minimum"] == .integer(30))
        #expect(lease["maximum"] == .integer(86400))
        // WHY: a bound must decorate the property, never replace what the probe read.
        #expect(lease[SchemaKeyword.description]?.stringValue == "how long the claim lasts")
    }

    @Test("a rule relating two arguments lands on the object, not on a property")
    func refinementLandsOnTheObject() throws {
        let schema = BoundedInput.derivedSchema
        #expect(schema["anyOf"]?.arrayValue?.count == 2)
        #expect(schema[SchemaKeyword.properties]?["anyOf"] == nil)
    }

    @Test("required is always written, and sorted — a set has no order")
    func requiredIsAlwaysWrittenAndSorted() throws {
        // WHY: the probe omits `required` when empty, which reads as "the server forgot to say".
        let optionalOnly = try #require(OptionalOnlyInput.derivedSchema[SchemaKeyword.required]?.arrayValue)
        #expect(optionalOnly.isEmpty)
        let bounded = try #require(BoundedInput.derivedSchema[SchemaKeyword.required]?.arrayValue)
        #expect(bounded.compactMap(\.stringValue) == ["reason"])
    }

    @Test("a tool's inputSchema IS its input's derived schema — one decoration, not two")
    func toolSchemaIsTheDerivedSchema() {
        #expect(BoundedTool.inputSchema == BoundedInput.derivedSchema)
    }
}

private struct OptionalOnlyInput: MCPToolInput {
    let note: String?
    enum CodingKeys: String, MCPToolArgument, CodingKey, CaseIterable {
        case note
        var help: String { "an optional note" }
    }
}

private struct BoundedOutput: Codable, Sendable {
    let ok: Bool
}

private struct BoundedTool: TypedMCPTool {
    static let name = "bounded"
    static let description = "A tool whose input carries bounds."

    func run(_ input: BoundedInput, context _: MCPContext) async throws -> TypedToolReply<BoundedOutput> {
        TypedToolReply(summary: input.reason, output: BoundedOutput(ok: true))
    }
}
