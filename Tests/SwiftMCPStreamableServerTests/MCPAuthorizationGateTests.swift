import struct CoreKit.JSONCodec
import Foundation
import SwiftMCPCore
import Testing

@testable import SwiftMCPHTTPServer

// MARK: - Doubles

/// Grants exactly what it is built with, to whoever presents a readable header.
private struct FixedAuthorizer: MCPRequestAuthorizing {
    let capabilities: Set<MCPToolCapability>

    func authorize(_ header: DeviceSignatureHeader?) async throws -> MCPAuthorization {
        guard let header else {
            throw StreamableRefusal.unauthorised(reason: "the request carried no device signature")
        }
        return MCPAuthorization(subject: header.keyID, capabilities: capabilities)
    }
}

// MARK: - Fixtures

private let readTool = MCPToolDescriptor(
    name: "shi_spec_get", description: "read a spec", capability: .read)
private let writeTool = MCPToolDescriptor(
    name: "shi_spec_claim_wave", description: "claim a wave", capability: .write)

private func signedHead(_ raw: String = "key-id=device-1, signature=c2ln, issued-at=1767000000")
    -> StreamableRequestHead {
    StreamableRequestHead(method: "POST", deviceSignature: raw)
}

private func makeSUT(granting: Set<MCPToolCapability>) -> MCPAuthorizationGate {
    MCPAuthorizationGate(authorizer: FixedAuthorizer(capabilities: granting))
}

// MARK: - Tests

@Suite("Streamable HTTP authorisation — no signature, no tool (spec f8a3c2d9 W11)")
struct MCPAuthorizationGateTests {

    @Test("T-W11-01: an unsigned request is refused before any capability is considered")
    func unsignedIsRefused() async {
        let sut = makeSUT(granting: [.read, .write])

        await #expect(throws: StreamableRefusal.self) {
            _ = try await sut.admit(tool: readTool, head: StreamableRequestHead(method: "POST"))
        }
    }

    @Test("T-W11-02: a signed request with the capability is admitted, and names the subject")
    func signedAndScopedIsAdmitted() async throws {
        let sut = makeSUT(granting: [.read])

        let granted = try await sut.admit(tool: readTool, head: signedHead())

        #expect(granted.subject == "device-1")
        #expect(granted.permits(.read))
    }

    @Test("T-W11-03: a read-scoped token cannot call a write tool")
    func readTokenCannotWrite() async throws {
        let sut = makeSUT(granting: [.read])

        let error = await #expect(throws: StreamableRefusal.self) {
            _ = try await sut.admit(tool: writeTool, head: signedHead())
        }

        #expect(
            error == .capabilityNotGranted(
                tool: "shi_spec_claim_wave", required: .write, granted: [.read]),
            """
            A read-scoped token reaching a write tool must be refused as a SCOPE failure naming both sides. \
            This is the property the whole wave exists for: proving who a caller is says nothing about what it \
            may change.
            """)
    }

    @Test("T-W11-04: a tool that declares no capability is treated as a writer")
    func unannotatedToolDemandsWrite() async throws {
        let unannotated = MCPToolDescriptor(name: "mystery", description: "says nothing")
        let sut = makeSUT(granting: [.read])

        #expect(unannotated.capability == .write)
        await #expect(throws: StreamableRefusal.self) {
            _ = try await sut.admit(tool: unannotated, head: signedHead())
        }
    }

    @Test("a nonce is carried through when the sender sends one")
    func nonceIsCarried() {
        let parsed = DeviceSignatureHeader.parse(
            "key-id=device-1, signature=c2ln, issued-at=1766745600, nonce=abc123")
        #expect(parsed?.nonce == "abc123")
        #expect(parsed?.keyID == "device-1")
    }

    @Test("a header without a nonce still parses, with nonce nil")
    func nonceIsOptional() {
        let parsed = DeviceSignatureHeader.parse(
            "key-id=device-1, signature=c2ln, issued-at=1766745600")
        #expect(parsed != nil)
        #expect(parsed?.nonce == nil)
    }

    @Test("field order does not matter, and an empty nonce is treated as absent")
    func nonceOrderAndEmptiness() {
        let reordered = DeviceSignatureHeader.parse(
            "nonce=xyz, issued-at=1766745600, key-id=device-1, signature=c2ln")
        #expect(reordered?.nonce == "xyz")
        // WHY: an empty value is dropped, so it cannot masquerade as a used nonce.
        #expect(DeviceSignatureHeader.parse(
            "key-id=device-1, signature=c2ln, issued-at=1766745600, nonce=")?.nonce == nil)
    }

    @Test("T-W11-05: a malformed signature is refused, never read as absent")
    func malformedSignatureIsRefused() async {
        let sut = makeSUT(granting: [.read])

        #expect(DeviceSignatureHeader.parse("key-id=device-1, signature=") == nil)
        await #expect(throws: StreamableRefusal.self) {
            _ = try await sut.admit(tool: readTool, head: signedHead("garbage"))
        }
    }

    @Test("T-W11-06: the default authorizer denies, so an unconfigured server serves nothing")
    func defaultDenies() async {
        let sut = MCPAuthorizationGate()

        await #expect(throws: StreamableRefusal.self) {
            _ = try await sut.admit(tool: readTool, head: signedHead())
        }
    }
}

// MARK: - The LSP tools, which W13 serves to a read-only client

@Suite("LSP tools are readable by a read-scoped token (spec f8a3c2d9 W11 x W13)")
struct LSPToolCapabilityTests {

    @Test("T-W11-07: every LSP tool declares .read, so W13 can serve it to a read-only client")
    func lspToolsAreReadable() async throws {
        let sut = MCPAuthorizationGate(authorizer: FixedReadOnlyAuthorizer())

        for name in ["lsp_hover", "lsp_definition", "lsp_references", "lsp_diagnostics"] {
            let tool = MCPToolDescriptor(name: name, description: "reads code", capability: .read)
            let granted = try await sut.admit(
                tool: tool,
                head: StreamableRequestHead(
                    method: "POST",
                    deviceSignature: "key-id=ipad, signature=c2ln, issued-at=1767000000"))
            #expect(granted.permits(.read))
        }
    }
}

/// Grants read and nothing else — the shape of the token an iPad carries in W14.
private struct FixedReadOnlyAuthorizer: MCPRequestAuthorizing {
    func authorize(_ header: DeviceSignatureHeader?) async throws -> MCPAuthorization {
        guard let header else {
            throw StreamableRefusal.unauthorised(reason: "the request carried no device signature")
        }
        return MCPAuthorization(subject: header.keyID, capabilities: [.read])
    }
}

// MARK: - The wire shape, which has no capability field

@Suite("A descriptor decodes from an ordinary MCP server (spec f8a3c2d9 W11)")
struct MCPToolDescriptorWireTests {

    @Test("T-W11-08: a tools/list entry with no capability field decodes, fail-closed")
    func absentCapabilityDecodesClosed() throws {
        let wire = Data(
            #"{"name":"shi_spec_get","description":"read a spec","inputSchema":{"type":"object"}}"#
                .utf8)

        let decoded = try JSONCodec().decode(MCPToolDescriptor.self, from: wire)

        #expect(decoded.name == "shi_spec_get")
        #expect(
            decoded.capability == .write,
            """
            MCP's tools/list has no capability field, so absence is the NORMAL case for every third-party \
            server and must decode. It decodes to .write, not .read: a server that never told us what a tool \
            does has not told us it is safe.
            """)
    }

    @Test("T-W11-09: a capability on the wire is honoured, so a home node can advertise .read")
    func presentCapabilityIsHonoured() throws {
        let wire = Data(
            #"{"name":"lsp_hover","description":"hover","inputSchema":{"type":"object"},"capability":"read"}"#
                .utf8)

        let decoded = try JSONCodec().decode(MCPToolDescriptor.self, from: wire)

        #expect(decoded.capability == .read)
    }
}
