import struct CoreKit.JSONCodec
import Foundation
import SwiftMCPCore
import Testing

@testable import SwiftMCPClient

@Suite("MCPHTTPToolClient")
struct MCPHTTPToolClientTests {

    private actor Recorder {
        private(set) var requests: [URLRequest] = []
        func record(_ request: URLRequest) { requests.append(request) }
    }

    private struct FakeTransport: MCPHTTPTransport {
        let recorder = Recorder()
        let status: Int
        let body: Data

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            await recorder.record(request)
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (body, response)
        }
    }

    private static func transport(status: Int = 200, _ json: String) -> FakeTransport {
        FakeTransport(status: status, body: Data(json.utf8))
    }

    private static func client(_ transport: FakeTransport, base: String = "http://localhost:9000") throws -> MCPHTTPToolClient {
        try MCPHTTPToolClient(id: "koharu", baseURL: base, transport: transport)
    }

    @Test("listTools is a GET of tools/list and decodes the descriptors")
    func listToolsIsAGet() async throws {
        let fake = Self.transport(#"{"tools":[{"name":"search","description":"find things","inputSchema":{"type":"object"}}]}"#)
        let tools = try await Self.client(fake).listTools()
        #expect(tools.map(\.name) == ["search"])
        let sent = try #require(await fake.recorder.requests.first)
        #expect(sent.httpMethod == "GET")
        #expect(sent.url?.absoluteString == "http://localhost:9000/tools/list")
        #expect(sent.httpBody == nil)
    }

    @Test("call is a POST of tools/call carrying the name and the arguments as JSON")
    func callIsAPost() async throws {
        let fake = Self.transport(#"{"content":[{"type":"text","text":"done"}]}"#)
        let result = try await Self.client(fake).call(tool: "search", arguments: .object(["q": .string("cats")]))
        let sent = try #require(await fake.recorder.requests.first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.absoluteString == "http://localhost:9000/tools/call")
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONCodec().decode(MCPToolCallRequest.self, from: try #require(sent.httpBody))
        #expect(body.name == "search")
        #expect(body.arguments == .object(["q": .string("cats")]))
        #expect(result.objectValue?["content"] != nil)
    }

    @Test("a server mounted under a path keeps that path, whatever its trailing slashes")
    func mountPathIsKept() async throws {
        let fake = Self.transport(#"{"tools":[]}"#)
        _ = try await Self.client(fake, base: "https://example.test:8443/mcp/v1//").listTools()
        let sent = try #require(await fake.recorder.requests.first)
        #expect(sent.url?.absoluteString == "https://example.test:8443/mcp/v1/tools/list")
    }

    @Test("a non-2xx answer is an error carrying the status and the start of the body")
    func httpFailure() async throws {
        let fake = Self.transport(status: 503, "overloaded")
        await #expect(throws: MCPHTTPClientError.httpStatus(503, body: "overloaded")) {
            _ = try await Self.client(fake).listTools()
        }
    }

    @Test("an answer that is not the promised shape is malformed, naming the route")
    func malformedAnswer() async throws {
        let fake = Self.transport(#"{"unexpected":true}"#)
        await #expect {
            _ = try await Self.client(fake).listTools()
        } throws: { error in
            guard case MCPHTTPClientError.malformedResponse(let message) = error else { return false }
            return message.hasPrefix("tools/list")
        }
    }

    @Test("an address that is empty, schemeless or hostless is refused naming why")
    func invalidAddresses() {
        #expect(throws: MCPHTTPClientError.invalidServerAddress(value: "  ", reason: "it is empty")) {
            _ = try MCPServerLocation(validating: "  ")
        }
        #expect(throws: (any Error).self) { _ = try MCPServerLocation(validating: "localhost:9000") }
        #expect(throws: (any Error).self) { _ = try MCPServerLocation(validating: "ftp://localhost") }
        #expect(throws: (any Error).self) { _ = try MCPServerLocation(validating: "http://") }
    }

    @Test("a client is usable as the protocol type a consumer injects")
    func injectableAsTheProtocol() async throws {
        let fake = Self.transport(#"{"tools":[]}"#)
        let client: any MCPToolClient = try Self.client(fake)
        #expect(client.id == "koharu")
        #expect(try await client.listTools().isEmpty)
        #expect(try await client.describe(tool: "missing") == nil)
    }
}
