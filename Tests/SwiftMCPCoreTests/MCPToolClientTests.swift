import enum CoreKit.JSONValue
import Foundation
import Testing

@testable import SwiftMCPCore

@Suite("MCPToolClient")
struct MCPToolClientTests {

    private struct FixedClient: MCPToolClient {
        let id = "fixed"
        let tools: [MCPToolDescriptor]

        func listTools() async throws -> [MCPToolDescriptor] { tools }

        func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
            ToolResultBuilder.success("ran \(name)")
        }
    }

    private static func descriptor(_ name: String) -> MCPToolDescriptor {
        MCPToolDescriptor(name: name, description: "the \(name) tool", inputSchema: MCPToolDescriptor.emptyObjectSchema)
    }

    @Test("the no-op client exports nothing")
    func noopExportsNothing() async throws {
        let client = NoopMCPToolClient()
        #expect(try await client.listTools().isEmpty)
        #expect(try await client.describe(tool: "anything") == nil)
    }

    @Test("the no-op client refuses a call by name instead of succeeding")
    func noopRefusesACall() async {
        await #expect(throws: MCPToolClientError.noSuchTool("shi_save_plan")) {
            _ = try await NoopMCPToolClient().call(tool: "shi_save_plan", arguments: nil)
        }
    }

    @Test("the no-op client can carry the id of the server it stands in for")
    func noopCarriesAnId() {
        #expect(NoopMCPToolClient().id == "noop")
        #expect(NoopMCPToolClient(id: "shikki-db").id == "shikki-db")
    }

    @Test("describe defaults to a search of the list, and answers nil for a tool the server lacks")
    func describeDefaultsToTheList() async throws {
        let client = FixedClient(tools: [Self.descriptor("a"), Self.descriptor("b")])
        #expect(try await client.describe(tool: "b")?.name == "b")
        #expect(try await client.describe(tool: "missing") == nil)
    }

    @Test("a conforming client runs a tool and returns the result envelope")
    func conformerRunsATool() async throws {
        let client = FixedClient(tools: [Self.descriptor("a")])
        let result = try await client.call(tool: "a", arguments: .object(["k": .string("v")]))
        #expect(result == ToolResultBuilder.success("ran a"))
    }

    @Test("any MCPToolClient is injectable behind the protocol type")
    func injectableAsAProtocolType() async throws {
        let clients: [any MCPToolClient] = [NoopMCPToolClient(), FixedClient(tools: [Self.descriptor("a")])]
        var total = 0
        for client in clients { total += try await client.listTools().count }
        #expect(total == 1)
    }
}
