import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Logging
import Testing

@testable import SwiftMCPCore

// MARK: - The example tools

/// Every tool these tests declare: its wire name and what it does.
private enum ExampleTool: String {
    case echo, grumpy, half, explode, listing

    var summary: String {
        switch self {
        case .echo: "Echoes a message."
        case .grumpy: "Answers isError, carrying a payload a careless client would decode."
        case .half: "Answers an output missing a required field."
        case .explode: "Takes an input that cannot be encoded."
        case .listing: "Answers a list."
        }
    }
}

/// What a tool that refuses says.
private enum Complaint: String {
    case storeClosed = "the store is closed"
}

// MARK: - The contract under test

private struct EchoInput: MCPToolInput, Encodable {
    let message: String
    let times: Int?

    enum CodingKeys: String, CodingKey, MCPToolArgument {
        case message, times

        var help: String {
            switch self {
            case .message: "What to echo."
            case .times: "How many times; once by default."
            }
        }
    }
}

private struct EchoOutput: Codable, Sendable, Equatable {
    let echoed: [String]
    let count: Int
}

private enum Echo: MCPToolContract {
    typealias Input = EchoInput
    typealias Output = EchoOutput

    static let toolName = ExampleTool.echo.rawValue
}

private struct EchoTool: MCPContractTool {
    typealias Contract = Echo

    static let description = ExampleTool.echo.summary

    func run(_ input: EchoInput, context _: MCPContext) async throws -> TypedToolReply<EchoOutput> {
        let times = input.times ?? 1
        let echoed = Array(repeating: input.message, count: times)
        return TypedToolReply(summary: "echoed \(times)", output: EchoOutput(echoed: echoed, count: times))
    }
}

// MARK: - A contract that drifted from the tool it names

private struct DriftedInput: MCPToolInput, Encodable {
    let message: String
    let tymes: Int

    enum CodingKeys: String, CodingKey, MCPToolArgument {
        case message, tymes

        var help: String { "" }
    }
}

private enum DriftedEcho: MCPToolContract {
    typealias Input = DriftedInput
    typealias Output = EchoOutput

    static let toolName = Echo.toolName
}

// MARK: - A tool that reports an error, with a payload that would decode

private enum Grumpy: MCPToolContract {
    typealias Input = MCPNoInput
    typealias Output = EchoOutput

    static let toolName = ExampleTool.grumpy.rawValue
}

private struct GrumpyTool: MCPTool {
    static let name = Grumpy.toolName
    static let description = ExampleTool.grumpy.summary
    static let inputSchema = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        .object([
            "isError": .bool(true),
            "content": .array([.object(["type": .string("text"), "text": .string(Complaint.storeClosed.rawValue)])]),
            "structuredContent": .object(["echoed": .array([.string("ghost")]), "count": .integer(7)]),
        ])
    }
}

// MARK: - A tool that answers without a required field

private enum Half: MCPToolContract {
    typealias Input = MCPNoInput
    typealias Output = EchoOutput

    static let toolName = ExampleTool.half.rawValue
}

private struct HalfTool: MCPTool {
    static let name = Half.toolName
    static let description = ExampleTool.half.summary
    static let inputSchema = MCPToolDescriptor.emptyObjectSchema

    func handle(_: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        .object([
            "content": .array([.object(["type": .string("text"), "text": .string("half an answer")])]),
            "structuredContent": .object(["echoed": .array([.string("a")])]),
        ])
    }
}

// MARK: - An input that cannot be encoded

private struct UnencodableInput: MCPToolInput, Encodable {
    let ratio: Double

    enum CodingKeys: String, CodingKey, MCPToolArgument {
        case ratio

        var help: String { "A number the JSON encoder refuses." }
    }
}

private enum Explode: MCPToolContract {
    typealias Input = UnencodableInput
    typealias Output = EchoOutput

    static let toolName = ExampleTool.explode.rawValue
}

// MARK: - A tool whose output is a list, so there is no structured content

private enum Listing: MCPToolContract {
    typealias Input = MCPNoInput
    typealias Output = [String]

    static let toolName = ExampleTool.listing.rawValue
}

private struct ListingTool: MCPContractTool {
    typealias Contract = Listing

    static let description = ExampleTool.listing.summary

    func run(_: MCPNoInput, context _: MCPContext) async throws -> TypedToolReply<[String]> {
        TypedToolReply(summary: "2 items", output: ["a", "b"])
    }
}

// MARK: - The clients

private let toolContext = MCPContext(logger: Logger(label: "contract-tests"), requestNumber: 0, requestId: nil)

private let registry: [MCPToolEntry] = [
    MCPToolEntry(tool: EchoTool()),
    MCPToolEntry(tool: GrumpyTool()),
    MCPToolEntry(tool: HalfTool()),
    MCPToolEntry(tool: ListingTool()),
]

private func entry(named name: String) throws -> MCPToolEntry {
    guard let entry = registry.first(where: { $0.name == name }) else { throw MCPToolClientError.noSuchTool(name) }
    return entry
}

/// A client that runs the registry in this process: no bytes, no framing, the shortest path a contract can take.
private struct InProcessClient: MCPToolClient {
    let id = "in-process"

    func listTools() async throws -> [MCPToolDescriptor] { registry.map(\.descriptor) }

    func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        try await entry(named: name).handler(arguments, toolContext)
    }
}

/// Every request the transport was handed, so a test can prove a refused call sent nothing.
private actor SentRequests {
    private(set) var all: [MCPHTTPRequest] = []

    func record(_ request: MCPHTTPRequest) { all.append(request) }
}

/// The far side of an HTTP hop: it reads JSON-RPC bytes off the request body, runs the registry, and writes the
/// answer back as bytes. Everything the contract sends therefore survives a real encode and decode.
private struct LoopbackTransport: MCPHTTPTransport {
    let sent: SentRequests

    var streams: Bool { false }

    func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse {
        await sent.record(request)
        let frame = try JSONCodec().decode(JSONRPCRequest.self, from: request.body ?? Data())
        switch frame.method {
        case "tools/list":
            let tools = JSONValue.array(registry.map(\.descriptor.jsonValue))
            return try Self.answer(id: frame.id, result: .object(["tools": tools]))
        case "tools/call":
            guard let name = frame.params?["name"]?.stringValue else {
                return try Self.failure(id: frame.id, message: "the call names no tool")
            }
            guard let found = registry.first(where: { $0.name == name }) else {
                return try Self.failure(id: frame.id, message: "no tool named \(name)")
            }
            let result = try await found.handler(frame.params?["arguments"], toolContext)
            return try Self.answer(id: frame.id, result: result)
        default:
            return try Self.failure(id: frame.id, message: "no method named \(frame.method)")
        }
    }

    func events(for _: MCPHTTPRequest) -> AsyncThrowingStream<MCPHTTPEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    private static func answer(id: JSONRPCId?, result: JSONValue) throws -> MCPHTTPResponse {
        MCPHTTPResponse(status: 200, body: try JSONCodec().encode(JSONRPCResponse(id: id, result: result)))
    }

    private static func failure(id: JSONRPCId?, message: String) throws -> MCPHTTPResponse {
        let error = MCPError(code: MCPError.methodNotFound, message: message)
        return MCPHTTPResponse(status: 200, body: try JSONCodec().encode(JSONRPCResponse(id: id, error: error)))
    }
}

private struct HTTPClient: MCPToolClient {
    static let endpoint = URL(string: "http://127.0.0.1:7777/mcp")!

    let id = "http"
    let transport: any MCPHTTPTransport

    func listTools() async throws -> [MCPToolDescriptor] {
        let result = try await send(JSONRPCRequest(id: .int(1), method: "tools/list"))
        return MCPToolDescriptor.list(fromToolsListResult: result)
    }

    func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        let params = JSONValue.object(["name": .string(name), "arguments": arguments ?? .object([:])])
        return try await send(JSONRPCRequest(id: .int(2), method: "tools/call", params: params))
    }

    private func send(_ frame: JSONRPCRequest) async throws -> JSONValue {
        let request = MCPHTTPRequest(
            method: .post, url: Self.endpoint,
            headers: [(name: "Content-Type", value: "application/json")],
            body: try JSONCodec().encode(frame))
        let response = try await transport.send(request)
        guard response.isSuccess else { throw MCPHTTPTransportError.status(response.status) }
        let answer = try JSONCodec().decode(JSONRPCResponse.self, from: response.body)
        if let error = answer.error { throw MCPToolClientError.noSuchTool(error.message) }
        guard let result = answer.result else {
            throw MCPHTTPTransportError.malformedEvent("the answer has neither a result nor an error")
        }
        return result
    }
}

// MARK: - Tests

@Suite("MCPToolContract: one declaration for the server and every client")
struct MCPToolContractTests {

    private static func clients() -> [any MCPToolClient] {
        [InProcessClient(), HTTPClient(transport: LoopbackTransport(sent: SentRequests()))]
    }

    // MARK: - T-MC-02

    @Test("T-MC-02 the tool's wire name is the contract's, so neither side spells it")
    func nameComesFromTheContract() async throws {
        #expect(EchoTool.name == Echo.toolName)
        #expect(MCPToolDescriptor(EchoTool.self).name == "echo")

        for client in Self.clients() {
            let advertised = try await client.listTools().map(\.name)
            #expect(advertised.contains(Echo.toolName), "\(client.id) must advertise the contract's tool")
        }
    }

    @Test("T-MC-02 the schema the server advertises is derived from the contract's input, help included")
    func schemaComesFromTheContractsInput() throws {
        let schema = EchoTool.inputSchema
        #expect(schema["properties"]?["message"]?["type"]?.stringValue == "string")
        #expect(schema["properties"]?["message"]?["description"]?.stringValue == "What to echo.")
        #expect(schema["properties"]?["times"]?["type"]?.stringValue == "integer")
        #expect(schema["required"]?.arrayValue?.compactMap(\.stringValue) == ["message"])
    }

    @Test("T-MC-02 the contract round-trips its input and output through every client")
    func roundTripsThroughEveryClient() async throws {
        for client in Self.clients() {
            let output = try await client.call(Echo.self, EchoInput(message: "hi", times: 3))
            #expect(output == EchoOutput(echoed: ["hi", "hi", "hi"], count: 3), "\(client.id)")

            let once = try await client.call(Echo.self, EchoInput(message: "solo", times: nil))
            #expect(once == EchoOutput(echoed: ["solo"], count: 1), "\(client.id) must drop an absent optional")
        }
    }

    @Test("T-MC-02 an output that is not an object is read out of the answer's text, through every client")
    func roundTripsAListOutput() async throws {
        for client in Self.clients() {
            #expect(try await client.call(Listing.self) == ["a", "b"], "\(client.id)")
        }
    }

    @Test("T-MC-02 the input becomes the tools/call arguments object, with the absent optional dropped")
    func inputBecomesTheArgumentsObject() throws {
        #expect(
            try Echo.arguments(EchoInput(message: "hi", times: 2))
                == .object(["message": .string("hi"), "times": .integer(2)]))
        #expect(try Echo.arguments(EchoInput(message: "hi", times: nil)) == .object(["message": .string("hi")]))
        #expect(try Grumpy.arguments(MCPNoInput()) == .object([:]), "a tool with no argument sends an empty object")
    }

    // MARK: - T-MC-03

    @Test("T-MC-03 an isError answer throws the tool's own message, and its payload is never decoded")
    func isErrorIsThrownNotDecoded() async throws {
        for client in Self.clients() {
            await #expect(
                throws: MCPToolCallError.toolReportedError(tool: "grumpy", message: Complaint.storeClosed.rawValue),
                "\(client.id) decoded an answer it was told was an error"
            ) {
                try await client.call(Grumpy.self)
            }
        }
    }

    @Test("T-MC-03 a contract that drifted from the server is refused by the server and thrown, not decoded")
    func driftIsThrown() async throws {
        for client in Self.clients() {
            let error = await #expect(throws: MCPToolCallError.self) {
                try await client.call(DriftedEcho.self, DriftedInput(message: "hi", tymes: 2))
            }
            guard case .toolReportedError(let tool, let message) = error else {
                Issue.record("\(client.id): expected a reported error, got \(String(describing: error))")
                continue
            }
            #expect(tool == "echo")
            #expect(message.contains("tymes"), "the server's own reason names the argument that drifted: \(message)")
        }
    }

    // MARK: - T-MC-04

    @Test("T-MC-04 a missing required field throws a typed error naming the tool and the field")
    func missingRequiredFieldIsNotADefault() async throws {
        for client in Self.clients() {
            let error = await #expect(throws: MCPToolCallError.self) {
                try await client.call(Half.self)
            }
            guard case .outputNotDecodable(let tool, let field, _) = error else {
                Issue.record("\(client.id): expected a decode failure, got \(String(describing: error))")
                continue
            }
            #expect(tool == "half")
            #expect(field == "count")
            #expect(error?.tool == "half")
        }
    }

    @Test("T-MC-04 an input that cannot be encoded throws a typed error naming the tool, and nothing is sent")
    func unencodableInputSendsNothing() async throws {
        let sent = SentRequests()
        let client = HTTPClient(transport: LoopbackTransport(sent: sent))

        let error = await #expect(throws: MCPToolCallError.self) {
            try await client.call(Explode.self, UnencodableInput(ratio: .infinity))
        }

        guard case .inputNotEncodable(let tool, let field, _) = error else {
            Issue.record("expected an encode refusal, got \(String(describing: error))")
            return
        }
        #expect(tool == "explode")
        #expect(field == "ratio")
        #expect(error?.sentNothing == true)
        let handed = await sent.all
        #expect(handed.isEmpty, "the call was refused, so the transport must have been handed nothing")
    }

    @Test("T-MC-04 the three failures are three different errors, each naming its tool")
    func theThreeFailuresAreDistinct() {
        let failures: [MCPToolCallError] = [
            .inputNotEncodable(tool: "explode", field: "ratio", reason: "not a number"),
            .toolReportedError(tool: "grumpy", message: Complaint.storeClosed.rawValue),
            .outputNotDecodable(tool: "half", field: "count", reason: "absent"),
        ]
        #expect(Set(failures.map(\.tool)) == ["explode", "grumpy", "half"])
        #expect(failures.map(\.sentNothing) == [true, false, false])
        #expect(failures.allSatisfy { $0.description.contains($0.tool) })
        #expect(failures[0] != failures[1] && failures[1] != failures[2])
    }

    @Test("T-MC-04 an answer with nothing to decode is named, not turned into an empty output")
    func anEmptyAnswerIsNamed() {
        let empty = JSONValue.object(["content": .array([])])
        let error = #expect(throws: MCPToolCallError.self) { try Echo.output(from: empty) }
        guard case .answerCarriesNoOutput(let tool, _) = error else {
            Issue.record("expected an empty-answer refusal, got \(String(describing: error))")
            return
        }
        #expect(tool == "echo")
    }
}
