import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How an HTTP request reaches the wire: injected, so the client is tested without a socket and a consumer may route
/// through its own networking layer.
public protocol MCPHTTPTransport: Sendable {
    /// Performs one request and returns the body with the HTTP response that carried it.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// The default transport: `URLSession`.
public struct URLSessionMCPHTTPTransport: MCPHTTPTransport {

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MCPHTTPClientError.malformedResponse("the server answered with something that is not HTTP")
        }
        return (data, http)
    }
}
