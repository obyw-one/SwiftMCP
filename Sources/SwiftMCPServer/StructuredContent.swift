import Foundation
import SwiftMCPCore

// MARK: - structuredContent

extension ToolResultBuilder {

    /// The `tools/call` result key that carries a machine-readable answer beside the human-readable
    /// `content` blocks.
    ///
    /// A client that understands the key reads the value; one that does not still reads the text block, which
    /// is why ``success(_:structuredContent:)`` always writes both.
    public static let structuredContentKey = "structuredContent"

    /// A successful result whose answer is BOTH text and data.
    ///
    /// The text block is what a model reads; `structuredContent` is what a program reads. They are two
    /// renderings of one answer and are written together so a caller cannot ship one without the other —
    /// MCP's own guidance is that a structured result keeps a text block for backwards compatibility, and a
    /// builder that made the text optional would let that guidance be forgotten per call site.
    ///
    /// The value is emitted verbatim. An MCP `structuredContent` is a JSON object; a caller that passes a
    /// scalar or an array gets exactly that on the wire, because this builder reports the caller's shape
    /// rather than wrapping it in a key the caller did not choose.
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

    /// An error result that still carries its data.
    ///
    /// A failure a program has to act on — a refusal with a reason code, a partial answer — is as structured
    /// as a success, and parsing it out of prose is what the key exists to avoid.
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

    /// The `structuredContent` of a `tools/call` result, or `nil` when the result carries none.
    ///
    /// Reads through the same key the builder writes, so a server and a client cannot disagree about its
    /// spelling.
    public var structuredContent: JSONValue? {
        self[ToolResultBuilder.structuredContentKey]
    }
}
