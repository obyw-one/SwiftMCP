import Foundation

// MARK: - MCPToolArgument

/// One argument of a tool, named by a case. The case is the only place its help text is written; the tool's schema
/// reads it from here.
public protocol MCPToolArgument: RawRepresentable, CaseIterable, Sendable where RawValue == String {
    /// What the argument is for, as a client's model reads it in the tool's schema.
    var help: String { get }
}

// MARK: - MCPToolInput

/// The model a typed tool's call decodes into. Its `CodingKeys` are the tool's arguments, one case each, and each case
/// carries its own help.
public protocol MCPToolInput: Decodable, Sendable {
    associatedtype CodingKeys: MCPToolArgument & CodingKey
}

// MARK: - MCPNoInput

/// The input of a tool that takes no argument.
public struct MCPNoInput: MCPToolInput {
    /// No argument: nothing can be created.
    public struct CodingKeys: MCPToolArgument, CodingKey {
        public static let allCases: [CodingKeys] = []

        public let rawValue: String
        public var stringValue: String { rawValue }
        public var intValue: Int? { nil }
        public var help: String { "" }

        public init?(rawValue: String) { nil }
        public init?(stringValue: String) { nil }
        public init?(intValue: Int) { nil }
    }

    public init() {}

    public init(from decoder: any Decoder) throws {}
}
