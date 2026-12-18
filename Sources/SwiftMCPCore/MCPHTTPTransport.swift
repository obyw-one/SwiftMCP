import Foundation

/// The one seam every MCP Streamable HTTP client and server goes through, declared here so it exists on every
/// platform of the matrix. The implementations arrive later: URLSession on Apple, NIO on Linux. Nothing in this
/// file may name an Apple-only symbol, because tvOS, visionOS and Linux all compile it.

/// A request the transport carries. Headers are ordered pairs, not a dictionary, so a repeated header survives.
public struct MCPHTTPRequest: Sendable, Equatable {
    public enum Method: String, Sendable, Equatable { case get = "GET", post = "POST", delete = "DELETE" }

    public let method: Method
    public let url: URL
    public let headers: [(name: String, value: String)]
    public let body: Data?

    public init(method: Method, url: URL, headers: [(name: String, value: String)] = [], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.method == rhs.method && lhs.url == rhs.url && lhs.body == rhs.body
            && lhs.headers.map { [$0.name, $0.value] } == rhs.headers.map { [$0.name, $0.value] }
    }
}

/// A whole response, for the unary case.
public struct MCPHTTPResponse: Sendable, Equatable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// One Server-Sent Event off a streaming response.
public struct MCPHTTPEvent: Sendable, Equatable {
    public let id: String?
    public let event: String?
    public let data: Data

    public init(id: String? = nil, event: String? = nil, data: Data) {
        self.id = id
        self.event = event
        self.data = data
    }
}

/// What a transport can fail with, in terms every platform shares.
public enum MCPHTTPTransportError: Error, Sendable, Equatable {
    case notConnected
    case status(Int)
    case malformedEvent(String)
    case cancelled
}

/// The seam. A unary call and a streaming call; a transport that cannot stream reports it rather than buffering
/// silently, because a buffered "stream" is the defect the probe of WS exists to detect.
public protocol MCPHTTPTransport: Sendable {
    var streams: Bool { get }
    func send(_ request: MCPHTTPRequest) async throws -> MCPHTTPResponse
    func events(for request: MCPHTTPRequest) -> AsyncThrowingStream<MCPHTTPEvent, Error>
}
