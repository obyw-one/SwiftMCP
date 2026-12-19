#if os(macOS) || os(Linux)
import AsyncHTTPClient
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOHTTP1
import SwiftMCPCore

/// The Linux-side Streamable HTTP transport, on the substrate WS measured: `async-http-client`.
///
/// Same conformance as the Apple client, same shared SSE parser and same resume policy — the only difference is
/// the socket underneath, which is exactly what the shared conformance suite asserts.
public struct NIOStreamableClient: MCPHTTPTransport {
    public let streams = true
    public let policy: ResumePolicy
    private let client: HTTPClient
    private let timeout: TimeAmount

    public init(client: HTTPClient, policy: ResumePolicy = ResumePolicy(), timeout: TimeAmount = .seconds(30)) {
        self.client = client
        self.policy = policy
        self.timeout = timeout
    }

    public func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse {
        do {
            var outgoing = HTTPClientRequest(url: request.url.absoluteString)
            outgoing.method = HTTPMethod(rawValue: request.method.rawValue)
            for header in request.headers { outgoing.headers.add(name: header.name, value: header.value) }
            if let body = request.body { outgoing.body = .bytes(ByteBuffer(bytes: body)) }
            let answer = try await client.execute(outgoing, timeout: timeout)
            var collected = try await answer.body.collect(upTo: 8 * 1024 * 1024)
            let bytes = collected.readData(length: collected.readableBytes) ?? Data()
            var headers: [String: String] = [:]
            for header in answer.headers { headers[header.name.lowercased()] = header.value }
            return MCPHTTPResponse(status: Int(answer.status.code), headers: headers, body: bytes)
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
