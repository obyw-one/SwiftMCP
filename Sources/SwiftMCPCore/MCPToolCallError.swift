import Foundation

// MARK: - MCPToolCallError

/// Why a typed tool call did not hand back its output.
///
/// Three things can go wrong and they are not interchangeable, so they are not one case: the input never reached
/// the wire, the tool answered that it failed, or the answer did not hold the output the contract promises. A
/// consumer that retries, that reports to a person, or that decides whether the call may have had an effect needs
/// to tell them apart — a single `callFailed(String)` forces it to read prose to find out.
///
/// Every case names the tool. A failure read in a log therefore says which tool it belongs to without the call
/// site adding that itself, which is the detail that goes missing when a wrapper re-throws.
public enum MCPToolCallError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {

    /// One field of the input could not be encoded; `field` is its wire spelling. Nothing was sent.
    case inputNotEncodable(tool: String, field: String, reason: String)

    /// The input encoded to something other than a JSON object, the only shape `tools/call` carries its
    /// `arguments` in. Nothing was sent.
    case inputNotAnObject(tool: String, input: String)

    /// The server answered `isError: true`. `message` is the tool's own text, reported as it was written and
    /// never decoded as if it were an output.
    case toolReportedError(tool: String, message: String)

    /// The answer carried a payload and it is not the contract's output: a required field is absent, or one has
    /// another type. `field` names it.
    case outputNotDecodable(tool: String, field: String, reason: String)

    /// The answer carried nothing to decode: no structured content, and no text holding JSON.
    case answerCarriesNoOutput(tool: String, reason: String)

    /// The tool every case names.
    public var tool: String {
        switch self {
        case .inputNotEncodable(let tool, _, _),
             .inputNotAnObject(let tool, _),
             .toolReportedError(let tool, _),
             .outputNotDecodable(let tool, _, _),
             .answerCarriesNoOutput(let tool, _):
            tool
        }
    }

    /// Whether the call is known to have sent nothing, so a caller may retry it without asking what it changed.
    public var sentNothing: Bool {
        switch self {
        case .inputNotEncodable, .inputNotAnObject: true
        case .toolReportedError, .outputNotDecodable, .answerCarriesNoOutput: false
        }
    }

    public var description: String {
        switch self {
        case .inputNotEncodable(let tool, let field, let reason):
            "the MCP tool '\(tool)' was not called: its input field '\(field)' is not encodable (\(reason)) — nothing was sent"
        case .inputNotAnObject(let tool, let input):
            "the MCP tool '\(tool)' was not called: '\(input)' encodes to JSON that is not an object — nothing was sent"
        case .toolReportedError(let tool, let message):
            "the MCP tool '\(tool)' reported an error: \(message)"
        case .outputNotDecodable(let tool, let field, let reason):
            "the MCP tool '\(tool)' answered, and its answer is not the contract's output at '\(field)': \(reason)"
        case .answerCarriesNoOutput(let tool, let reason):
            "the MCP tool '\(tool)' answered with no output to decode: \(reason)"
        }
    }

    public var errorDescription: String? { description }
}
