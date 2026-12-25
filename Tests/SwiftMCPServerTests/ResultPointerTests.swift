import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Logging
import Testing

@testable import SwiftMCPCore
@testable import SwiftMCPServer

// MARK: - Fixtures

/// 16 000 bytes — comfortably over the 4 096-byte default threshold.
private let bulk = String(repeating: "payload ", count: 2000)

private struct BulkyTool: MCPTool {
    static let name = "bulky"
    static let summary = "Answers something far too large to inline."
    static let description = "Answers something far too large to inline, every time."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.success(bulk)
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

private struct FailingTool: MCPTool {
    static let name = "failing"
    static let summary = "Always answers an error."
    static let description = "Always answers an error."
    static let inputSchema: JSONValue = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        ToolResultBuilder.error("it went wrong, and this error is \(bulk.count) bytes: \(bulk)")
    }
}

/// A store that refuses, to prove the gate fails OPEN.
private struct RefusingStore: ResultStore {
    struct Refused: Error {}
    func save(_: String, text _: String) async throws { throw Refused() }
    func load(_: String) async throws -> String? { nil }
}

private func text(of result: JSONValue) -> String {
    result.objectValue?["content"]?.arrayValue?
        .compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n") ?? ""
}

private let context = MCPContext(
    logger: Logger(label: "test"), requestNumber: 1, requestId: .string("test"))

// MARK: - The gate

@Suite("PointerGate — a bulky result waits outside the context")
struct PointerGateTests {

    @Test("over the threshold: head + pointer + the exact call that retrieves the rest")
    func bulkyBecomesAPointer() async throws {
        let store = InMemoryResultStore()
        let gated = PointerGatedTool(BulkyTool(), gate: PointerGate(store: store))
        let answer = text(of: try await gated.handle(nil, context: context))

        #expect(answer.contains("16000 bytes stored"))
        #expect(answer.contains("pointer: res_"))
        #expect(answer.contains("retrieve: fetch_result"))
        #expect(answer.utf8.count < bulk.utf8.count / 10)
    }

    @Test("under the threshold passes through untouched — the gate costs nothing")
    func smallIsUntouched() async throws {
        let gated = PointerGatedTool(SmallTool(), gate: PointerGate(store: InMemoryResultStore()))
        #expect(text(of: try await gated.handle(nil, context: context)) == "short")
    }

    @Test("an ERROR is never stored, however bulky: a caller must see what went wrong")
    func errorsPassThrough() async throws {
        let gated = PointerGatedTool(FailingTool(), gate: PointerGate(store: InMemoryResultStore()))
        let result = try await gated.handle(nil, context: context)
        #expect(result.objectValue?["isError"] == .bool(true))
        #expect(text(of: result).contains("it went wrong"))
    }

    @Test("a store that refuses FAILS OPEN — the original answer, never a lost one")
    func aRefusingStoreFailsOpen() async throws {
        let gated = PointerGatedTool(BulkyTool(), gate: PointerGate(store: RefusingStore()))
        #expect(text(of: try await gated.handle(nil, context: context)) == bulk)
    }

    @Test("threshold 0 disables the gate")
    func zeroThresholdDisables() async throws {
        let gate = PointerGate(policy: PointerPolicy(thresholdBytes: 0), store: InMemoryResultStore())
        let gated = PointerGatedTool(BulkyTool(), gate: gate)
        #expect(text(of: try await gated.handle(nil, context: context)) == bulk)
    }

    @Test("a gated tool is the same tool in the catalogue")
    func gatingIsInvisibleInTheCatalogue() {
        #expect(PointerGatedTool<BulkyTool>.name == BulkyTool.name)
        #expect(PointerGatedTool<BulkyTool>.summary == BulkyTool.summary)
        #expect(PointerGatedTool<BulkyTool>.description == BulkyTool.description)
    }

    @Test("the same payload always mints the same pointer")
    func pointersAreContentAddressed() {
        #expect(ResultPointer.id(for: bulk) == ResultPointer.id(for: bulk))
        #expect(ResultPointer.id(for: bulk) != ResultPointer.id(for: bulk + "!"))
        #expect(ResultPointer.isValid(ResultPointer.id(for: bulk)))
    }

    @Test("only ids this type mints are valid — the store key becomes a path")
    func traversalIsRefusedAtTheDoor() {
        #expect(!ResultPointer.isValid("../../etc/passwd"))
        #expect(!ResultPointer.isValid("res_../../etc"))
        #expect(!ResultPointer.isValid("res_ABCDEF0123456789"))
        #expect(!ResultPointer.isValid("res_abc"))
    }
}

// MARK: - fetch_result

@Suite("fetch_result — the stored bytes, by window")
struct FetchResultToolTests {

    private func stored() async throws -> (store: InMemoryResultStore, id: String) {
        let store = InMemoryResultStore()
        let gated = PointerGatedTool(BulkyTool(), gate: PointerGate(store: store))
        let answer = text(of: try await gated.handle(nil, context: context))
        let id = try #require(
            answer.split(separator: "\n").first { $0.hasPrefix("pointer: ") }?
                .dropFirst("pointer: ".count)).trimmingCharacters(in: .whitespaces)
        return (store, id)
    }

    @Test("no window returns the payload WHOLE and byte-exact")
    func wholePayload() async throws {
        let (store, id) = try await stored()
        let result = try await FetchResultTool(store: store)
            .handle(.object(["id": .string(id)]), context: context)
        #expect(text(of: result) == bulk)
    }

    @Test("offset and length return exactly that window")
    func aWindow() async throws {
        let (store, id) = try await stored()
        let result = try await FetchResultTool(store: store)
            .handle(
                .object(["id": .string(id), "offset": .integer(8), "length": .integer(7)]),
                context: context)
        #expect(text(of: result) == "payload")
    }

    @Test("consecutive windows reassemble the payload exactly")
    func windowsReassemble() async throws {
        let (store, id) = try await stored()
        let tool = FetchResultTool(store: store)
        var rebuilt = ""
        for offset in stride(from: 0, to: bulk.count, by: 4000) {
            let result = try await tool.handle(
                .object([
                    "id": .string(id), "offset": .integer(Int64(offset)),
                    "length": .integer(4000),
                ]), context: context)
            rebuilt += text(of: result)
        }
        #expect(rebuilt == bulk)
    }

    @Test("a window past the end is empty, not an error")
    func pastTheEnd() async throws {
        let (store, id) = try await stored()
        let result = try await FetchResultTool(store: store)
            .handle(
                .object(["id": .string(id), "offset": .integer(999_999)]), context: context)
        #expect(text(of: result).isEmpty)
        #expect(result.objectValue?["isError"] != .bool(true))
    }

    @Test("an id that was never stored is an error that says so")
    func unknownId() async throws {
        let result = try await FetchResultTool(store: InMemoryResultStore())
            .handle(.object(["id": .string("res_0123456789abcdef")]), context: context)
        #expect(result.objectValue?["isError"] == .bool(true))
        #expect(text(of: result).contains("no stored result"))
    }

    @Test("an id that is not a pointer is refused before the store is touched")
    func malformedId() async throws {
        let result = try await FetchResultTool(store: InMemoryResultStore())
            .handle(.object(["id": .string("../../etc/passwd")]), context: context)
        #expect(result.objectValue?["isError"] == .bool(true))
        #expect(text(of: result).contains("is not a pointer id"))
    }

    @Test("a missing id is refused")
    func missingId() async throws {
        let result = try await FetchResultTool(store: InMemoryResultStore())
            .handle(.object([:]), context: context)
        #expect(result.objectValue?["isError"] == .bool(true))
    }

    @Test("the retrieval command the envelope prints is the call this tool accepts")
    func theAdvertisedCallIsTheRealOne() async throws {
        let (store, id) = try await stored()
        let command = PointerGate.retrievalCommand(id: id)
        #expect(command.hasPrefix("\(FetchResultTool.name) "))
        let arguments = try #require(
            command.dropFirst(FetchResultTool.name.count + 1).data(using: .utf8))
        let decoded = try JSONCodec().decode(JSONValue.self, from: arguments)
        let advertised = try #require(decoded.objectValue?["id"]?.stringValue)
        let result = try await FetchResultTool(store: store)
            .handle(.object(["id": .string(advertised)]), context: context)
        #expect(text(of: result) == bulk)
    }
}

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
        let content = try #require(result.objectValue?["structuredContent"]?.objectValue)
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
