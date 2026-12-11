import struct CoreKit.JSONCodec
import protocol CoreKit.JSONCoding
import enum CoreKit.PathVocabulary
import Foundation
import SwiftMCPCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Errors

public enum MCPHTTPClientError: Error, Equatable, Sendable {
    /// The configured address is not a usable http(s) URL.
    case invalidServerAddress(value: String, reason: String)
    /// The server answered with a non-2xx status.
    case httpStatus(Int, body: String)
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

    func url(appending route: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        let base = URL(string: "\(scheme)://\(host)")
        guard var url = components.url ?? base else { return nil }
        for segment in mountPath + route { url = url.appending(component: segment) }
        return url
    }
}

// MARK: - MCPHTTPToolClient

/// An `MCPToolClient` over a plain HTTP MCP server: `GET <mount>/tools/list` and `POST <mount>/tools/call`.
///
/// The route shapes are typed Codable models, encoded and decoded through the fleet codec; the transport is injected.
public struct MCPHTTPToolClient: MCPToolClient {

    public let id: String
    public let location: MCPServerLocation
    private let transport: any MCPHTTPTransport
    private let codec: any JSONCoding

    public init(
        id: String,
        baseURL: String,
        transport: any MCPHTTPTransport = URLSessionMCPHTTPTransport(),
        codec: any JSONCoding = JSONCodec()
    ) throws(MCPHTTPClientError) {
        self.id = id
        self.location = try MCPServerLocation(validating: baseURL)
        self.transport = transport
        self.codec = codec
    }

    public func listTools() async throws -> [MCPToolDescriptor] {
        let body = try await perform(method: "GET", route: ["tools", "list"], body: nil)
        return try decode(MCPToolsListResponse.self, from: body, route: "tools/list").tools
    }

    public func call(tool name: String, arguments: JSONValue?) async throws -> JSONValue {
        let payload = try codec.encode(MCPToolCallRequest(name: name, arguments: arguments))
        let body = try await perform(method: "POST", route: ["tools", "call"], body: payload)
        return try decode(JSONValue.self, from: body, route: "tools/call")
    }

    private func perform(method: String, route: [String], body: Data?) async throws -> Data {
        guard let url = location.url(appending: route) else {
            throw MCPHTTPClientError.invalidServerAddress(value: String(describing: location), reason: "it cannot be turned into a URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw MCPHTTPClientError.httpStatus(response.statusCode, body: String(bytes: data.prefix(512), encoding: .utf8) ?? "")
        }
        return data
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data, route: String) throws -> Value {
        do {
            return try codec.decode(type, from: data)
        } catch {
            throw MCPHTTPClientError.malformedResponse("\(route): \(error)")
        }
    }
}
