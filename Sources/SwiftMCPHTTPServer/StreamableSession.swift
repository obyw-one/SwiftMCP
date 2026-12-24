import Foundation
import SwiftMCPCore

/// The identifier the server hands out on `initialize` and requires on every later request.
public struct SessionID: Sendable, Equatable, Hashable {
    public let value: String
    public init(value: String = UUID().uuidString) { self.value = value }
}

/// Why a session is no longer in the table. A caller that gets "unknown session" cannot tell a typo from a
/// capacity eviction, and the two need different answers, so the reason is typed and kept.
public enum SessionEviction: String, Sendable, Equatable {
    case expired
    case capacity
    case closed
}

/// Why a request was refused before any MCP method ran.
public enum StreamableRefusal: Error, Sendable, Equatable {
    case sessionRequired
    case unknownSession(String)
    case sessionEvicted(String, SessionEviction)
    case foreignOrigin(String)
    /// The caller proved nothing, or proved something this server does not trust.
    case unauthorised(reason: String)
    /// The caller is known, but its token does not carry what this tool needs. Both sides are named so the
    /// client can ask for the right scope instead of retrying the same call.
    case capabilityNotGranted(tool: String, required: MCPToolCapability, granted: Set<MCPToolCapability>)
    case revisionTooOld(String)
    /// The revision carries Streamable HTTP but this server does not implement it. Carries what IS implemented,
    /// so the client is told what to ask for instead of being left to guess.
    case revisionUnsupported(String, supported: [String])
    case plainBindNotLoopback(String)
    /// The body was larger than the policy's ceiling. Carries the ceiling, not the size, because the server stops
    /// counting at the limit rather than buffering to find out how far past it went.
    case bodyTooLarge(limit: Int)
}

/// The session table: bounded in count and in age, because a server that keeps every session it ever saw is a
/// memory leak with a protocol in front of it.
public actor SessionTable {
    public let capacity: Int
    public let idleTimeout: TimeInterval

    private struct Entry { var lastSeen: Date; var revision: MCPProtocolRevision }
    private var entries: [SessionID: Entry] = [:]
    private var evicted: [SessionID: SessionEviction] = [:]

    public init(capacity: Int = 512, idleTimeout: TimeInterval = 1800) {
        self.capacity = capacity
        self.idleTimeout = idleTimeout
    }

    /// Opens a session for a client that has just initialised. Oldest-first eviction keeps the table bounded.
    public func open(revision: MCPProtocolRevision, now: Date = Date()) -> SessionID {
        sweep(now: now)
        if entries.count >= capacity, let oldest = entries.min(by: { $0.value.lastSeen < $1.value.lastSeen })?.key {
            entries[oldest] = nil
            evicted[oldest] = .capacity
        }
        let id = SessionID()
        entries[id] = Entry(lastSeen: now, revision: revision)
        return id
    }

    /// Touches a session and reports what to tell a client whose session is not usable.
    public func touch(_ id: SessionID?, now: Date = Date()) throws(StreamableRefusal) -> SessionID {
        sweep(now: now)
        guard let id else { throw .sessionRequired }
        if let reason = evicted[id] { throw .sessionEvicted(id.value, reason) }
        guard var entry = entries[id] else { throw .unknownSession(id.value) }
        entry.lastSeen = now
        entries[id] = entry
        return id
    }

    public func close(_ id: SessionID) {
        entries[id] = nil
        evicted[id] = .closed
    }

    public var count: Int { entries.count }
    public func evictionReason(_ id: SessionID) -> SessionEviction? { evicted[id] }

    private func sweep(now: Date) {
        for (id, entry) in entries where now.timeIntervalSince(entry.lastSeen) > idleTimeout {
            entries[id] = nil
            evicted[id] = .expired
        }
    }
}
