import Foundation

extension MCPHTTPEvent {
    /// Parses a `text/event-stream` body into its events.
    ///
    /// Shared by both transports on purpose: a client that parses SSE differently from its sibling is a defect
    /// that appears on one platform only, which is the hardest kind to find.
    public static func parse(sse body: Data) -> [MCPHTTPEvent] {
        guard let text = String(data: body, encoding: .utf8) else { return [] }
        var events: [MCPHTTPEvent] = []
        for block in text.components(separatedBy: "\n\n") where !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var id: String?
            var name: String?
            var payload = ""
            for line in block.split(separator: "\n", omittingEmptySubsequences: true) {
                if line.hasPrefix("id:") {
                    id = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("event:") {
                    name = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    let chunk = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    payload += payload.isEmpty ? chunk : "\n" + chunk
                }
            }
            events.append(MCPHTTPEvent(id: id, event: name, data: Data(payload.utf8)))
        }
        return events
    }

    /// The id as the integer the replay log counts in, when it is one.
    public var sequence: Int? { id.flatMap(Int.init) }
}
