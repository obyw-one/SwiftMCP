#if os(macOS) || os(Linux)
import struct CoreKit.JSONCodec
import Foundation

/// The only two facts the TRANSPORT needs from a JSON-RPC message: which method it names, and whether it carries
/// an `id`. Everything else is the server's business.
///
/// A typed model rather than a dictionary read: the transport decides whether to open a session and whether to
/// answer at all from these two fields, and a mis-read of either is a protocol bug. `id` is decoded as presence
/// only, because JSON-RPC allows a string, a number or null and the transport never looks at the value.
struct JSONRPCEnvelope: Decodable, Sendable {
    let method: String?
    let carriesID: Bool

    private enum CodingKeys: String, CodingKey { case method, id }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        method = try fields.decodeIfPresent(String.self, forKey: .method)
        carriesID = fields.contains(.id)
    }

    /// Decodes one message, or nil when the bytes are not a JSON-RPC object at all.
    static func decode(_ body: Data?) -> JSONRPCEnvelope? {
        guard let body else { return nil }
        return try? JSONCodec().decode(JSONRPCEnvelope.self, from: body)
    }

    /// Whether the bytes parse as JSON at all. A body that does not is a -32700, not a crash.
    static func isWellFormed(_ body: Data) -> Bool {
        (try? JSONCodec().decode(JSONRPCEnvelope.self, from: body)) != nil
    }

    /// A notification names a method and carries no id, so JSON-RPC says there is nothing to answer.
    var isNotification: Bool { method != nil && !carriesID }
}
#endif
