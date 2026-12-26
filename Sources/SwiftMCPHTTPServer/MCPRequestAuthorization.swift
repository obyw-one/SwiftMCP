// WHY: names StreamableRequestHead, which lives behind this same guard in StreamableHTTPHandler.swift — without it 0.16.0-0.19.0 shipped unbuildable off macOS. Covered by T-12.
#if os(macOS) || os(Linux)

import Foundation
import SwiftMCPCore

// MARK: - MCPAuthorization

/// What one authorised caller is allowed to do.
///
/// `subject` is who the signature proved the caller to be — a device, not a person — and is carried so a refusal
/// and an audit line can name it without the server re-deriving it from the header.
public struct MCPAuthorization: Sendable, Equatable {
    public let subject: String
    public let capabilities: Set<MCPToolCapability>

    public init(subject: String, capabilities: Set<MCPToolCapability>) {
        self.subject = subject
        self.capabilities = capabilities
    }

    /// Whether this caller may invoke a tool needing `capability`.
    public func permits(_ capability: MCPToolCapability) -> Bool {
        capabilities.contains(capability)
    }
}

// MARK: - DeviceSignatureHeader

/// The parsed form of the device-signed header, before any cryptography.
///
/// Parsing is separated from verification on purpose: this library knows the WIRE SHAPE of the header, and the
/// host knows what a valid key is. Keeping the split here means SwiftMCP needs no crypto dependency and no
/// opinion about whose keys are trusted, while still refusing a malformed header identically for every consumer.
public struct DeviceSignatureHeader: Sendable, Equatable {
    public let keyID: String
    public let signature: String
    public let issuedAt: Date

    /// The single-use value a host uses to refuse a REPLAY, absent when the sender sends none.
    ///
    /// `issuedAt` bounds how old a credential may be; it cannot stop the same credential being
    /// presented twice inside that window. Only a value the host records once can, so a host that
    /// wants replay protection needs this on the wire. SwiftMCP carries it and never interprets
    /// it: whether a nonce is required, how long it is remembered and what a repeat means are the
    /// host's decisions, made in `MCPRequestAuthorizing` with the rest of its trust policy.
    public let nonce: String?

    public init(keyID: String, signature: String, issuedAt: Date, nonce: String? = nil) {
        self.keyID = keyID
        self.signature = signature
        self.issuedAt = issuedAt
        self.nonce = nonce
    }

    /// Parses `key-id=<id>, signature=<base64>, issued-at=<unix seconds>[, nonce=<value>]`.
    ///
    /// Returns `nil` for anything it cannot read in full. A partially understood credential is never a partial
    /// grant: the caller turns `nil` into a refusal.
    public static func parse(_ raw: String) -> DeviceSignatureHeader? {
        var fields: [String: String] = [:]
        for part in raw.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            fields[key] = value
        }
        guard let keyID = fields["key-id"],
              let signature = fields["signature"],
              let issuedRaw = fields["issued-at"],
              let issued = TimeInterval(issuedRaw)
        else { return nil }
        return DeviceSignatureHeader(
            keyID: keyID, signature: signature, issuedAt: Date(timeIntervalSince1970: issued),
            nonce: fields["nonce"])
    }
}

// MARK: - MCPRequestAuthorizing

/// Decides whether a request is allowed, and with what capabilities.
///
/// A seam rather than a built-in verifier, because the trust decision is the HOST's: on the shikki home node the
/// device key is bound to a Hanko capability token, and binding that here would put a product's auth kit inside a
/// general MCP library and force it on every other consumer. SwiftMCP owns the ENFORCEMENT — the order of checks,
/// and that a missing authorizer denies — while the host owns what counts as a valid key.
public protocol MCPRequestAuthorizing: Sendable {
    func authorize(_ header: DeviceSignatureHeader?) async throws -> MCPAuthorization
}

// MARK: - DenyAllAuthorizer

/// Refuses everything. The default, so that forgetting to wire an authorizer cannot open a server.
///
/// The alternative default — allow-all on loopback — was rejected: it is correct exactly until someone binds the
/// server to a tailnet and the allow-all stays, which is the configuration mistake this wave exists to prevent.
public struct DenyAllAuthorizer: MCPRequestAuthorizing {
    public init() {}

    public func authorize(_ header: DeviceSignatureHeader?) async throws -> MCPAuthorization {
        throw StreamableRefusal.unauthorised(reason: "no authorizer is configured, so every request is refused")
    }
}

// MARK: - MCPAuthorizationGate

/// Runs the two checks a tool call must pass, in the order that makes them meaningful.
///
/// Identity first, then capability. The order is not cosmetic: asking "may this caller write" before establishing
/// WHO it is would answer from an unverified claim, and a refusal for the wrong reason tells an attacker which
/// half it cleared. A caller that proves nothing is refused as unauthorised and never reaches the scope check.
public struct MCPAuthorizationGate: Sendable {
    private let authorizer: any MCPRequestAuthorizing

    /// - Parameter authorizer: defaults to ``DenyAllAuthorizer``, so an unconfigured server serves nothing.
    public init(authorizer: any MCPRequestAuthorizing = DenyAllAuthorizer()) {
        self.authorizer = authorizer
    }

    /// Authorises the request, then checks the tool's capability against what was granted.
    public func admit(
        tool: MCPToolDescriptor, head: StreamableRequestHead
    ) async throws -> MCPAuthorization {
        let parsed = head.deviceSignature.flatMap(DeviceSignatureHeader.parse)
        if head.deviceSignature != nil, parsed == nil {
            throw StreamableRefusal.unauthorised(reason: "the device-signed header could not be read")
        }
        let authorization = try await authorizer.authorize(parsed)
        let required = tool.capability
        guard authorization.permits(required) else {
            throw StreamableRefusal.capabilityNotGranted(
                tool: tool.name, required: required, granted: authorization.capabilities)
        }
        return authorization
    }
}

#endif
