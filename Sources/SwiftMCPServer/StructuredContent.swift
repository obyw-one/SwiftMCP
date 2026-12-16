import enum CoreKit.JSONValue
import Foundation
import SwiftMCPCore

// MARK: - structuredContent

extension ToolResultBuilder {

    /// The `tools/call` result key that carries a machine-readable answer beside the human-readable `content` blocks.
    /// A client that does not know the key still reads the text, which is why ``success(_:structuredContent:)`` writes both.
    public static let structuredContentKey = "structuredContent"

    /// A successful result whose answer is both text and data, written together so a caller cannot ship one without the other.
    /// The value is emitted verbatim: the builder reports the caller's shape and does not wrap it in a key.
    public static func success(_ message: String, structuredContent: JSONValue) -> JSONValue {
        .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(message),
                ]),
            ]),
            structuredContentKey: structuredContent,
        ])
    }

    /// An error result that still carries its data, for a failure a program has to act on, such as a refusal with a reason code.
    public static func error(_ message: String, structuredContent: JSONValue) -> JSONValue {
        .object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(message),
                ]),
            ]),
            "isError": .bool(true),
            structuredContentKey: structuredContent,
        ])
    }
}

extension JSONValue {

    /// The `structuredContent` of a `tools/call` result, or `nil` when it carries none; it reads the key the builder writes.
    public var structuredContent: JSONValue? {
        self[ToolResultBuilder.structuredContentKey]
    }
}
