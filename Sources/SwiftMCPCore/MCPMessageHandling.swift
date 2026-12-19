import Foundation

/// What a transport needs from a server: hand it one JSON-RPC message, get back the answer, or `nil` when the
/// message was a notification and the protocol says there is nothing to answer.
///
/// The seam exists so `SwiftMCPHTTPServer` can SERVE a request without depending on `SwiftMCPServer`: the
/// transport layer may not name the implementation it carries. `MCPServer` conforms to it, and so does any
/// double a test wants to put in its place.
public protocol MCPMessageHandling: Sendable {
    func handleMessage(_ message: String) async -> String?
}
