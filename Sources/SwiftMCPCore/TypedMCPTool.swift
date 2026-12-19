import struct CoreKit.DoctorFinding
import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation

// MARK: - TypedToolReply

/// What a typed tool answers: the line a person reads and the model a client parses.
public struct TypedToolReply<Output: Encodable & Sendable>: Sendable {
    public let summary: String
    public let output: Output

    public init(summary: String, output: Output) {
        self.summary = summary
        self.output = output
    }
}

// MARK: - TypedMCPTool

/// A tool declared by its models: `Input` is what a call must decode into, `Output` what the tool answers.
public protocol TypedMCPTool: MCPTool {
    associatedtype Input: MCPToolInput
    associatedtype Output: Encodable & Sendable

    /// How this tool's answer is written as text; `nil`, the default, takes the server's.
    static var outputRenderer: (any MCPOutputRendering)? { get }

    func run(_ input: Input, context: MCPContext) async throws -> TypedToolReply<Output>
}

// MARK: - MCPContractTool

/// A typed tool that serves an ``MCPToolContract``: its input is the contract, so its name, its schema and its output
/// are the ones a client calling ``MCPToolClient/call(_:)`` uses. Renaming the tool or changing a field is a change
/// neither side can miss.
///
/// Only `description` and `run(_:context:)` are left to write.
public protocol MCPContractTool: TypedMCPTool where Input: MCPToolContract, Output == Input.Output {}

extension MCPContractTool {
    public static var name: String { Input.toolName.rawValue }
}

extension TypedMCPTool {
    public static var outputRenderer: (any MCPOutputRendering)? { nil }

    public static var inputSchema: JSONValue {
        let derived = ToolSchemaProbe.schema(for: Input.self)
        guard var object = derived.objectValue, var properties = object["properties"]?.objectValue else { return derived }
        for argument in Input.CodingKeys.allCases where !argument.help.isEmpty {
            guard var property = properties[argument.rawValue]?.objectValue else { continue }
            property["description"] = .string(argument.help)
            properties[argument.rawValue] = .object(property)
        }
        object["properties"] = .object(properties)
        return .object(object)
    }

    /// Findings when the arguments declared by `Input.CodingKeys` and the properties the model decodes disagree, or an
    /// argument has no help.
    public func doctor() async throws -> [DoctorFinding] {
        let declared = Set(Input.CodingKeys.allCases.map(\.rawValue))
        let decoded = Set(Self.inputSchema["properties"]?.objectValue?.keys.map { $0 } ?? [])
        var findings = declared.subtracting(decoded).sorted().map {
            DoctorFinding(message: "\(Self.name): argument '\($0)' is declared but the input never decodes it", severity: .crit)
        }
        findings += decoded.subtracting(declared).sorted().map {
            DoctorFinding(message: "\(Self.name): the input decodes '\($0)' but no argument declares it", severity: .crit)
        }
        findings += Input.CodingKeys.allCases.filter { $0.help.isEmpty }.map {
            DoctorFinding(message: "\(Self.name): argument '\($0.rawValue)' has no help", severity: .warn)
        }
        return findings
    }

    public func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        let problems = ToolArgumentCheck.problems(arguments: params, schema: Self.inputSchema)
        guard problems.isEmpty else { return refusal(problems.joined(separator: "; ")) }
        let input: Input
        do {
            let data = try JSONCodec().encode(params ?? .object([:]))
            input = try JSONCodec().decode(Input.self, from: data)
        } catch {
            return refusal("the arguments do not decode into \(Input.self): \(error)")
        }
        let reply = try await run(input, context: context)
        let encoded = try JSONCodec().encode(reply.output)
        let output = try JSONCodec().decode(JSONValue.self, from: encoded)
        let text: String
        do {
            text = try (Self.outputRenderer ?? context.outputRenderer).text(summary: reply.summary, output: output)
        } catch {
            context.logger.warning("\(Self.name): the output renderer failed (\(error)); the text is compact JSON")
            text = try CompactJSONOutput().text(summary: reply.summary, output: output)
        }
        var fields: [String: JSONValue] = ["content": .array([.object(["type": .string("text"), "text": .string(text)])])]
        if case .object = output { fields["structuredContent"] = output }
        let envelope = JSONValue.object(fields)
        return DispositionReport(disposition: .satisfied, tool: Self.name, ran: true).attached(to: envelope)
    }

    private func refusal(_ reason: String) -> JSONValue {
        DispositionReport(disposition: .refused, tool: Self.name, ran: false, reason: reason).attached()
    }
}
