import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation

// MARK: - MCPOutputRendering

/// How a typed tool's answer is written as the text of its result, chosen per server or per tool.
/// `structuredContent` is not rendered: it stays the Codable payload for a client that parses.
public protocol MCPOutputRendering: Sendable {
    /// The text content for a tool's `summary` and the `output` it answered.
    func text(summary: String, output: JSONValue) throws -> String
}

// MARK: - CompactJSONOutput

/// The summary, then the output on one line as compact JSON. The default: any client can read it.
public struct CompactJSONOutput: MCPOutputRendering {
    public init() {}

    public func text(summary: String, output: JSONValue) throws -> String {
        let compact = String(decoding: try JSONCodec().encode(output), as: UTF8.self)
        return [summary, compact].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

// MARK: - SummaryOnlyOutput

/// The summary alone, for a client known to read `structuredContent`.
public struct SummaryOnlyOutput: MCPOutputRendering {
    public init() {}

    public func text(summary: String, output _: JSONValue) throws -> String { summary }
}
