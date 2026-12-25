// DescribeToolTool.swift — the other half of a cheap catalogue.
//
// Listing summaries is only honest if the full text is one call away. This is that call.

import enum CoreKit.JSONValue
import Foundation
import SwiftMCPCore

/// `describe_tool` — the full description and input schema of one tool, by name.
public struct DescribeToolTool: MCPTool {
    public static let name = "describe_tool"
    public static let summary = "Full description and input schema of one tool, by name."
    public static let description = """
        Returns one tool's complete description and its input schema. The catalogue lists a \
        single line per tool to stay cheap to read; this is how the rest is fetched, for the \
        one tool a caller has actually decided to use.
        """
    public static let capability: MCPToolCapability = .read
    public static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "required": .array([.string("name")]),
        "properties": .object([
            "name": .object([
                "type": .string("string"),
                "description": .string("The tool's name, as tools/list gives it."),
            ]),
        ]),
    ])

    private let catalogue: @Sendable () async -> [MCPToolDescriptor]

    /// - Parameter catalogue: the FULL descriptors, summaries not substituted —
    ///   `MCPServer.fullDescriptors()`. Passed as a closure so this tool can be registered on
    ///   the very server it reads, which it could not do by holding one.
    public init(catalogue: @escaping @Sendable () async -> [MCPToolDescriptor]) {
        self.catalogue = catalogue
    }

    public func handle(_ params: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        guard let wanted = params?.objectValue?["name"]?.stringValue, !wanted.isEmpty else {
            return ToolResultBuilder.error("\(Self.name): 'name' is required")
        }
        let tools = await catalogue()
        guard let tool = tools.first(where: { $0.name == wanted }) else {
            // WHY: a model that guessed a name is one correction away, so name the near misses.
            let near = tools.map(\.name).filter { $0.contains(wanted) || wanted.contains($0) }
            let hint = near.isEmpty ? "" : " Did you mean: \(near.prefix(5).joined(separator: ", "))?"
            return ToolResultBuilder.error("\(Self.name): no tool named '\(wanted)'.\(hint)")
        }
        return ToolResultBuilder.success(
            "",
            structuredContent: .object([
                "name": .string(tool.name),
                "summary": .string(tool.summary),
                "description": .string(tool.description),
                "inputSchema": tool.inputSchema,
            ]))
    }
}
