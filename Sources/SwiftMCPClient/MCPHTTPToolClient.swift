import enum CoreKit.JSONValue
import struct CoreKit.JSONCodec
import protocol CoreKit.JSONCoding
import enum CoreKit.PathVocabulary
import Foundation
import NetKit
import SwiftMCPCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Errors

public enum MCPHTTPClientError: Error, Equatable, Sendable {
    /// The configured address is not a usable http(s) URL.
    case invalidServerAddress(value: String, reason: String)
    /// The server answered with a non-2xx status.
    case httpStatus(Int)
    /// The server's answer could not be read as the shape the route promises.
    case malformedResponse(String)
}

// MARK: - Wire shapes

struct MCPToolsListResponse: Codable, Sendable, Equatable {
    let tools: [MCPToolDescriptor]
}

struct MCPToolCallRequest: Codable, Sendable, Equatable {
    let name: String
    let arguments: JSONValue?
}

// MARK: - MCPServerLocation

/// A validated http(s) server address: scheme, host, optional port and the path the server is mounted under.
public struct MCPServerLocation: Sendable, Equatable {
    public let scheme: String
    public let host: String
    public let port: Int?
    public let mountPath: [String]

    public init(validating text: String) throws(MCPHTTPClientError) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .invalidServerAddress(value: text, reason: "it is empty")
        }
        guard let components = URLComponents(string: trimmed) else {
            throw .invalidServerAddress(value: trimmed, reason: "it is not a URL")
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw .invalidServerAddress(
                value: trimmed, reason: "it names no http or https scheme — write http:// in front of the host")
        }
        guard let host = components.host, !host.isEmpty else {
            throw .invalidServerAddress(value: trimmed, reason: "it names no host")
        }
        self.scheme = scheme
        self.host = host
        self.port = components.port
        let segments = components.url?.pathComponents.dropFirst() ?? []
        self.mountPath = segments.filter { !$0.isEmpty && $0 != PathVocabulary.wireSeparator }
    }

    /// The mount path as NetKit's `apiPath`: empty, or the segments behind a leading separator.
    var apiPath: String {
        mountPath.isEmpty ? "" : PathVocabulary.wireSeparator + mountPath.joined(separator: PathVocabulary.wireSeparator)
    }
}

// MARK: - MCPHTTPToolClient

public struct MCPHTTPToolClient: MCPToolClient {

    public let id: String
    public let location: MCPServerLocation
    private let client: TypedNetworkClient

    /// - Parameters:
    ///   - baseURL: the server's address, `http(s)://host[:port][/mount]`; refused naming why when it is not one.
    ///   - client: NetKit's typed client, with its `HTTPTransport` injected; the default is a live `URLSession`.
    public init(
        id: String,
        baseURL: String,
        client: TypedNetworkClient = TypedNetworkClient()
    ) throws(MCPHTTPClientError) {
        self.id = id
        self.location = try MCPServerLocation(validating: baseURL)
        self.client = client
    }

    public func listTools() async throws -> [MCPToolDescriptor] {
        let answer: MCPToolsListResponse = try await send(MCPToolsListEndPoint(location: location))
        return answer.tools
    }

    public func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        try await send(MCPToolCallEndPoint(location: location, requestBody: MCPToolCallRequest(name: name, arguments: arguments)))
    }

    private func send<Response: Decodable & Sendable>(_ endPoint: some TypedEndPoint) async throws -> Response {
        do {
            return try await client.send(endPoint)
        } catch NetworkError.unexpectedStatusCode(let status, _) {
            throw MCPHTTPClientError.httpStatus(status)
        } catch let error as NetworkError {
            throw MCPHTTPClientError.malformedResponse("\(endPoint.path): \(error)")
        }
    }
}

// MARK: - End points

private struct MCPToolsListEndPoint: TypedEndPoint {
    let location: MCPServerLocation
    let path = "/tools/list"
    let method = RequestMethod.GET
    let header: [String: String]? = nil
    let requestBody: NoRequestBody? = nil
    var scheme: String { location.scheme }
    var host: String { location.host }
    var port: Int? { location.port }
    var apiPath: String { location.apiPath }
}

private struct MCPToolCallEndPoint: TypedEndPoint {
    let location: MCPServerLocation
    let path = "/tools/call"
    let method = RequestMethod.POST
    let header: [String: String]? = ["Content-Type": "application/json"]
    let requestBody: MCPToolCallRequest?
    var scheme: String { location.scheme }
    var host: String { location.host }
    var port: Int? { location.port }
    var apiPath: String { location.apiPath }
}
