import CoreKit
import Foundation
import SwiftMCPCore

/// The names the language-server tools answer to: the one spelling, used by the schema, the dispatch and the grants.
public enum LSPToolName: String, CaseIterable, Sendable {
    case hover = "lsp_hover"
    case definition = "lsp_definition"
    case references = "lsp_references"
    case diagnostics = "lsp_diagnostics"
}

/// The language server as four MCP tools over any ``LSPClientProtocol``.
public enum LSPTools {
    /// The id a host's journal and grants know the server by.
    public static let serverID = "swift-lsp"

    /// The tools over `client`, the server booted lazily for `projectRoot` on the first call.
    public static func all(client: any LSPClientProtocol, projectRoot: String) -> [any MCPTool] {
        let session = LSPToolSession(client: client, projectRoot: projectRoot)
        return [
            LSPHoverTool(session: session), LSPDefinitionTool(session: session),
            LSPReferencesTool(session: session), LSPDiagnosticsTool(session: session),
        ]
    }
}

/// The client and the project it serves; `ready()` boots the server once and refuses a failure by name.
struct LSPToolSession: Sendable {
    let client: any LSPClientProtocol
    let projectRoot: String

    func ready() async throws {
        if await client.isInitialized { return }
        try await client.initialize(projectRoot: projectRoot)
    }

    /// Runs `body` on a ready server; an LSP failure goes back to the model as the tool's result.
    func run(_ body: () async throws -> String) async -> JSONValue {
        do {
            try await ready()
            return ToolResultBuilder.success(try await body())
        } catch {
            return ToolResultBuilder.error("language server: \(error)")
        }
    }

    static func argument(_ name: String, in params: JSONValue?) -> String? {
        params?[name]?.stringValue
    }

    static func number(_ name: String, in params: JSONValue?) -> Int? {
        params?[name]?.intValue
    }

    static func render(_ location: LSPLocation) -> String {
        "\(location.file):\(location.line):\(location.column)"
    }

    static func missing(_ name: String) -> JSONValue {
        ToolResultBuilder.error("missing required argument '\(name)'")
    }
}

struct LSPHoverTool: MCPTool {
    /// Reading code answers a question and changes nothing, so a read-scoped token may call it.
    static let capability: MCPToolCapability = .read
    static let name = LSPToolName.hover.rawValue
    static let description = "The type and documentation of the symbol at a position in a Swift file."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "file": .object(["type": .string("string"), "description": .string("Absolute path of the file.")]),
            "line": .object(["type": .string("integer"), "description": .string("1-based line.")]),
            "column": .object(["type": .string("integer"), "description": .string("1-based column.")]),
        ]),
        "required": .array([.string("file"), .string("line"), .string("column")]),
    ])
    let session: LSPToolSession

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        guard let file = LSPToolSession.argument("file", in: params) else { return LSPToolSession.missing("file") }
        guard let line = LSPToolSession.number("line", in: params) else { return LSPToolSession.missing("line") }
        guard let column = LSPToolSession.number("column", in: params) else { return LSPToolSession.missing("column") }
        return await session.run {
            guard let info = try await session.client.hover(file: file, line: line, col: column) else {
                return "no type information at \(file):\(line):\(column)"
            }
            return [info.type, info.documentation].compactMap { $0 }.joined(separator: "\n")
        }
    }
}

struct LSPDefinitionTool: MCPTool {
    /// Reading code answers a question and changes nothing, so a read-scoped token may call it.
    static let capability: MCPToolCapability = .read
    static let name = LSPToolName.definition.rawValue
    static let description = "Where a symbol is defined."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["symbol": .object(["type": .string("string")])]),
        "required": .array([.string("symbol")]),
    ])
    let session: LSPToolSession

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        guard let symbol = LSPToolSession.argument("symbol", in: params) else { return LSPToolSession.missing("symbol") }
        return await session.run {
            guard let location = try await session.client.definition(symbol: symbol) else {
                return "no definition found for \(symbol)"
            }
            return LSPToolSession.render(location)
        }
    }
}

struct LSPReferencesTool: MCPTool {
    /// Reading code answers a question and changes nothing, so a read-scoped token may call it.
    static let capability: MCPToolCapability = .read
    static let name = LSPToolName.references.rawValue
    static let description = "Every place that refers to a symbol."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["symbol": .object(["type": .string("string")])]),
        "required": .array([.string("symbol")]),
    ])
    let session: LSPToolSession

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        guard let symbol = LSPToolSession.argument("symbol", in: params) else { return LSPToolSession.missing("symbol") }
        return await session.run {
            let locations = try await session.client.references(symbol: symbol)
            guard !locations.isEmpty else { return "no reference found for \(symbol)" }
            return locations.map(LSPToolSession.render).joined(separator: "\n")
        }
    }
}

struct LSPDiagnosticsTool: MCPTool {
    /// Reading code answers a question and changes nothing, so a read-scoped token may call it.
    static let capability: MCPToolCapability = .read
    static let name = LSPToolName.diagnostics.rawValue
    static let description = "The compiler's diagnostics for a Swift file."
    static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["file": .object(["type": .string("string")])]),
        "required": .array([.string("file")]),
    ])
    let session: LSPToolSession

    func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        guard let file = LSPToolSession.argument("file", in: params) else { return LSPToolSession.missing("file") }
        return await session.run {
            let found = try await session.client.diagnostics(file: file)
            guard !found.isEmpty else { return "no diagnostic for \(file)" }
            return found.map { "\($0.file):\($0.line):\($0.column): \($0.severity.rawValue): \($0.message)" }
                .joined(separator: "\n")
        }
    }
}
