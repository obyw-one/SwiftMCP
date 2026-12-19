import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation

// MARK: - MCPToolContract

/// One call of one tool, declared once for both sides of the wire: the value holds the arguments, the type names
/// the tool and the output its answer holds.
///
/// A client hands the value to ``MCPToolClient/call(_:)`` and receives ``Output``. A server's ``MCPContractTool``
/// takes the same type as its input, so its name, its schema and its decoding read this one declaration.
///
/// The contracts of a particular server live in that server's own package: this protocol names no server and no
/// transport.
public protocol MCPToolContract: MCPToolInput, Encodable {

    /// What the answer holds, decoded.
    associatedtype Output: Decodable & Sendable

    /// The server's closed list of tools, an enum whose raw values are the wire names. A `String` does not
    /// conform, so a contract cannot name a tool its server does not list.
    associatedtype ToolName: RawRepresentable & Sendable where ToolName.RawValue == String

    /// The case of ``ToolName`` this contract calls.
    static var toolName: ToolName { get }
}

// MARK: - MCPNoArgumentContract

/// The contract of a tool that takes no argument: only its name and its output are left to declare.
public protocol MCPNoArgumentContract: MCPToolContract where CodingKeys == MCPNoInput.CodingKeys {
    init()
}

extension MCPNoArgumentContract {
    public init(from _: any Decoder) throws { self.init() }

    /// The empty JSON object.
    public func encode(to encoder: any Encoder) throws {
        _ = encoder.container(keyedBy: CodingKeys.self)
    }
}

// MARK: - The wire, in both directions

extension MCPToolContract {

    /// This call as the `arguments` object of a `tools/call`.
    ///
    /// Throws ``MCPToolCallError/inputNotEncodable(tool:field:reason:)`` or
    /// ``MCPToolCallError/inputNotAnObject(tool:input:)`` rather than sending a bag that lost a field: a write
    /// tool called with silently dropped arguments is a save that looks like it happened.
    public func arguments() throws(MCPToolCallError) -> JSONValue {
        let data: Data
        do {
            data = try JSONCodec().encode(self)
        } catch {
            let refusal = Self.refusal(from: error)
            throw .inputNotEncodable(tool: Self.toolName.rawValue, field: refusal.field, reason: refusal.reason)
        }
        guard let value = try? JSONCodec().decode(JSONValue.self, from: data), case .object = value else {
            throw .inputNotAnObject(tool: Self.toolName.rawValue, input: String(describing: Self.self))
        }
        return value
    }

    /// The contract's output read out of a `tools/call` answer.
    ///
    /// An answer marked `isError` is never decoded: it throws
    /// ``MCPToolCallError/toolReportedError(tool:message:)`` carrying the tool's own message. That is the
    /// difference between a failure a caller can report and a failure that arrives as a default-valued output.
    ///
    /// The payload is the answer's `structuredContent` when it has one, which is what a tool whose output is an
    /// object attaches. Otherwise it is the JSON in the first text block, read from its first `{` or `[` so a
    /// summary line in front of it does not hide it.
    public static func output(from answer: JSONValue) throws(MCPToolCallError) -> Output {
        guard answer["isError"]?.boolValue != true else {
            throw .toolReportedError(tool: toolName.rawValue, message: Self.message(in: answer))
        }
        if let structured = answer["structuredContent"] {
            return try Self.decode(structured)
        }
        guard let text = Self.firstText(in: answer) else {
            throw .answerCarriesNoOutput(
                tool: toolName.rawValue, reason: "it carries neither structuredContent nor a text content block")
        }
        return try Self.decode(json: text)
    }

    private static func decode(_ payload: JSONValue) throws(MCPToolCallError) -> Output {
        guard let data = try? JSONCodec().encode(payload) else {
            throw .answerCarriesNoOutput(tool: toolName.rawValue, reason: "its structured content cannot be written back as JSON")
        }
        return try Self.decode(data)
    }

    private static func decode(json text: String) throws(MCPToolCallError) -> Output {
        var first: MCPToolCallError?
        for candidate in Self.jsonCandidates(in: text) {
            do {
                return try Self.decode(Data(candidate.utf8))
            } catch {
                first = first ?? error
            }
        }
        throw first ?? .answerCarriesNoOutput(tool: toolName.rawValue, reason: "its text content holds no JSON")
    }

    private static func decode(_ data: Data) throws(MCPToolCallError) -> Output {
        do {
            return try JSONCodec().decode(Output.self, from: data)
        } catch let error as DecodingError {
            throw .outputNotDecodable(tool: toolName.rawValue, field: Self.field(of: error), reason: Self.reason(of: error))
        } catch {
            throw .outputNotDecodable(tool: toolName.rawValue, field: String(describing: Output.self), reason: "\(error)")
        }
    }

    /// The text to try as the output, most likely first: what follows the first `{` or `[`, then the whole block
    /// when that is something else.
    private static func jsonCandidates(in text: String) -> [String] {
        guard let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return [text] }
        let tail = String(text[start...])
        return tail == text ? [text] : [tail, text]
    }

    private static func firstText(in answer: JSONValue) -> String? {
        answer["content"]?.arrayValue?.first { $0["type"]?.stringValue == "text" }?["text"]?.stringValue
    }

    /// What an `isError` answer says: the disposition's own reason when the server attached one, else the first
    /// text block.
    private static func message(in answer: JSONValue) -> String {
        if let reason = answer["_meta"]?[DispositionReport.metaKey]?["reason"]?.stringValue { return reason }
        if let text = Self.firstText(in: answer) { return text }
        return "it marked the answer isError and wrote no message"
    }

    private static func refusal(from error: any Error) -> (field: String, reason: String) {
        guard case .invalidValue(_, let context) = error as? EncodingError else {
            return (String(describing: Self.self), "\(error)")
        }
        return (Self.name(of: context.codingPath, fallback: String(describing: Self.self)), context.debugDescription)
    }

    private static func field(of error: DecodingError) -> String {
        let fallback = String(describing: Output.self)
        switch error {
        case .keyNotFound(let key, let context):
            return Self.name(of: context.codingPath + [key], fallback: fallback)
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return Self.name(of: context.codingPath, fallback: fallback)
        @unknown default:
            return fallback
        }
    }

    private static func reason(of error: DecodingError) -> String {
        switch error {
        case .keyNotFound(_, let context), .typeMismatch(_, let context), .valueNotFound(_, let context),
             .dataCorrupted(let context):
            return context.debugDescription
        @unknown default:
            return "\(error)"
        }
    }

    private static func name(of path: [any CodingKey], fallback: String) -> String {
        let names = path.map(\.stringValue).filter { !$0.isEmpty }
        return names.isEmpty ? fallback : names.joined(separator: ".")
    }
}
