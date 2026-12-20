import enum CoreKit.JSONValue
import Foundation

// MARK: - The typed door

extension MCPToolClient {

    /// Sends `contract` and answers its typed output, through whichever client this is: in process, over stdio
    /// or over HTTP.
    ///
    /// - Throws: ``MCPToolCallError``. An input that cannot be encoded is refused before anything is sent, an
    ///   `isError` answer throws the tool's own message instead of being decoded, and an answer that is not the
    ///   contract's output names the field that disagrees. Transport failures are the client's own errors,
    ///   unchanged.
    public func call<Contract: MCPToolContract>(_ contract: Contract) async throws -> Contract.Output {
        let arguments: JSONValue = try contract.arguments()
        let answer = try await call(tool: Contract.toolName.rawValue, arguments: arguments)
        return try Contract.output(from: answer)
    }
}
