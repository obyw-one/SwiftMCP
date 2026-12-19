#if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
import Foundation
import SwiftMCPCore

/// The Apple-platform Streamable HTTP transport, on `URLSession`.
///
/// It exists because the client half of this bridge must run on tvOS and visionOS, where a NIO transport would
/// add a dependency for no gain: `URLSession` is already present and already carries TLS, proxies and the
/// system's own connection policy.
public struct AppleStreamableClient: MCPHTTPTransport {
    public let streams = true
    public let policy: ResumePolicy
    private let session: URLSession

    public init(session: URLSession = .shared, policy: ResumePolicy = ResumePolicy()) {
        self.session = session
        self.policy = policy
    }

    public func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for header in request.headers { urlRequest.setValue(header.value, forHTTPHeaderField: header.name) }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw StreamableClientError.transportFailed("the answer was not an HTTP response")
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                guard let name = key as? String, let text = value as? String else { continue }
                headers[name.lowercased()] = text
            }
            return MCPHTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as StreamableClientError {
            throw error
        } catch {
            throw StreamableClientError.transportFailed("\(error)")
        }
    }

    public func events(for request: MCPHTTPRequest) -> AsyncThrowingStream<MCPHTTPEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let answer = try await send(request)
                    guard answer.status == 200 else { throw StreamableClientError.refused(status: answer.status) }
                    for event in MCPHTTPEvent.parse(sse: answer.body) { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
