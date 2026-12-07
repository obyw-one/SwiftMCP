import Foundation

/// How a child's stderr is read: what one chunk means, and the capped tail kept for diagnostics.
public enum MCPStderr {

    /// What the reader does with one chunk of stderr.
    public enum Action: Sendable, Equatable {
        case stop
        case discard
        case append(String)
    }

    /// The most bytes of stderr a child keeps.
    public static let tailMaxBytes = 4096

    /// An empty chunk ends the stream, bytes that are not UTF-8 are dropped, text is appended.
    public static func action(for data: Data) -> Action {
        guard !data.isEmpty else { return .stop }
        guard let text = String(data: data, encoding: .utf8) else { return .discard }
        return .append(text)
    }

    /// `text` cut from the front until it fits `tailMaxBytes`, so the END of the output survives.
    public static func trimmedTail(_ text: String) -> String {
        var tail = Substring(text)
        while tail.utf8.count > tailMaxBytes {
            tail = tail.dropFirst(max(1, (tail.utf8.count - tailMaxBytes) / 4))
        }
        return String(tail)
    }
}
