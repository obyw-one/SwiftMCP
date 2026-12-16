import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation

// MARK: - CallDisposition

/// How one `tools/call` ended.
public enum CallDisposition: String, Codable, Sendable, CaseIterable {
  /// The tool answered and did what it was asked.
  case satisfied
  /// Nothing was done, and the same call would be refused again.
  case refused
  /// Nothing was done; the same call may succeed if sent again.
  case transient
  /// It may have been done: check before sending it again.
  case indeterminate
}

// MARK: - DispositionReport

/// The evidence a result carries under ``ToolCallPolicy/strict``.
public struct DispositionReport: Codable, Sendable, Equatable {
  /// Where the report sits in a result's `_meta`.
  public static let metaKey = "mcp/disposition"

  public let disposition: CallDisposition
  public let tool: String
  /// Whether the tool's handler ran.
  public let ran: Bool
  public let reason: String?

  public init(disposition: CallDisposition, tool: String, ran: Bool, reason: String? = nil) {
    self.disposition = disposition
    self.tool = tool
    self.ran = ran
    self.reason = reason
  }

  /// `result` with this report added after its own content, so a reader of the
  /// first block still reads the tool's answer. Anything but `satisfied` is an
  /// MCP error.
  public func attached(to result: JSONValue = .object([:])) -> JSONValue {
    var envelope = result.objectValue ?? [:]
    var content = envelope["content"]?.arrayValue ?? []
    content.append(.object(["type": .string("text"), "text": .string(line)]))
    var meta = envelope["_meta"]?.objectValue ?? [:]
    meta[Self.metaKey] = wire
    envelope["content"] = .array(content)
    envelope["isError"] = .bool(disposition != .satisfied)
    envelope["_meta"] = .object(meta)
    return .object(envelope)
  }

  private var wire: JSONValue {
    var object: [String: JSONValue] = [
      "disposition": .string(disposition.rawValue),
      "tool": .string(tool),
      "ran": .bool(ran),
    ]
    if let reason { object["reason"] = .string(reason) }
    return .object(object)
  }

  private var line: String {
    guard let data = try? JSONCodec().encode(wire),
      let text = String(bytes: data, encoding: .utf8)
    else { return "{\"disposition\":\"\(disposition.rawValue)\"}" }
    return text
  }
}

// MARK: - ToolCallFailure

/// What a handler throws when it can prove it did nothing. Any other throw is
/// reported as ``CallDisposition/indeterminate``.
public enum ToolCallFailure: Error, Sendable, Equatable, LocalizedError, CustomStringConvertible {
  /// The same call would fail again.
  case refused(String)
  /// The same call may succeed later.
  case transient(String)

  public var disposition: CallDisposition {
    switch self {
    case .refused: .refused
    case .transient: .transient
    }
  }

  public var description: String {
    switch self {
    case .refused(let reason), .transient(let reason): reason
    }
  }

  public var errorDescription: String? { description }
}

// MARK: - ToolCallPolicy

/// What a server does with a call before and after the handler.
public enum ToolCallPolicy: Sendable, Equatable {
  /// Arguments go to the handler as sent; results are the handler's own.
  case passthrough
  /// Arguments are held to the tool's schema and every result carries a
  /// ``DispositionReport``.
  case strict
}
