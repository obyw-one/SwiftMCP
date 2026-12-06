import Foundation

extension JSONEncoder {
  /// The wire form: deterministic key order, COMPACT.
  ///
  /// `sortedKeys` because a JSON-RPC frame's bytes are framed, compared in
  /// tests and read by a human debugging the wire — two encodes of the same
  /// value must produce the same bytes. This is the one encoder the SDK's
  /// server and harness write through.
  public static let mcp: JSONEncoder = {
    // swiftlint:disable:next json_primitive_outside_the_codec
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }()

  /// ``mcp`` + pretty-printing — for a human reading a tool declaration in a
  /// terminal, never for anything framed on the wire.
  public static let mcpPretty: JSONEncoder = {
    // swiftlint:disable:next json_primitive_outside_the_codec
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    return encoder
  }()

  /// The `.mcp.json` DOCUMENT form: ``mcp`` + pretty + slashes left intact so a
  /// path in the file stays greppable. For a human-edited config document,
  /// never for a framed wire message.
  public static let mcpConfig: JSONEncoder = {
    // swiftlint:disable:next json_primitive_outside_the_codec
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return encoder
  }()
}

extension JSONDecoder {
  /// The read twin of ``JSONEncoder/mcp``: whatever it writes, this reads.
  public static let mcp: JSONDecoder = {
    // swiftlint:disable:next json_primitive_outside_the_codec
    JSONDecoder()
  }()
}
