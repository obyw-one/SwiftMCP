import enum CoreKit.JSONValue
import Foundation
import SwiftMCPCore
import ToonFormat

// MARK: - ToonOutput

/// A typed tool's answer as TOON text: the summary, then the output in the form a model reads with the fewest tokens.
/// `structuredContent` is untouched. The text comes from ``AgentRenderer``'s one call into the TOON writer.
public struct ToonOutput: MCPOutputRendering {
    private let renderer: AgentRenderer

    public init(encoding: AgentRenderer.Encoding = .default) {
        renderer = AgentRenderer(encoding: encoding)
    }

    public func text(summary: String, output: JSONValue) throws -> String {
        let toon = try renderer.encode(Self.toonValue(for: output))
        return [summary, toon].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The output as a TOON value, with an object's keys in sorted order so two answers of one shape read alike.
    static func toonValue(for value: JSONValue) -> TOONValue {
        switch value {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .integer(let number): .int(number)
        case .double(let number): .double(number)
        case .string(let text): .string(text)
        case .array(let items): .array(items.map(toonValue))
        case .object(let fields):
            .object(
                fields.keys.sorted().reduce(into: TOONObject()) { object, key in
                    object[key] = toonValue(for: fields[key] ?? .null)
                })
        }
    }
}
