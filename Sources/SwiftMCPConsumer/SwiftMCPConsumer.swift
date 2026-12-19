import Foundation
import SwiftMCPCore

/// The consumer build: it names the public surface so the pipeline proves the package LINKS on every platform of
/// the matrix, not merely that its graph resolves (BR-T0-01). It ships no behaviour.
public enum SwiftMCPConsumer {
    /// Touches the transport seam and the envelope types on every platform that compiles this target.
    public static func surface() -> String {
        let request = MCPHTTPRequest(method: .post, url: URL(fileURLWithPath: "."), headers: [], body: nil)
        let response = MCPHTTPResponse(status: 200)
        let event = MCPHTTPEvent(data: Data())
        return "\(request.method.rawValue) \(response.isSuccess) \(event.data.count)"
    }
}
