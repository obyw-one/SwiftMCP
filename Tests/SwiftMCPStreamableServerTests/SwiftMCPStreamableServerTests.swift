import Foundation
import SwiftMCPCore
import Testing
@testable import SwiftMCPHTTPServer
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// W3 of spec f8a3c2d9: the Streamable HTTP server's rules. Every decision is taken over headers and state, so
/// the suite proves them without binding a port.
@Suite("SwiftMCP Streamable HTTP server")
struct SwiftMCPStreamableServerTests {

    static func router(origins: Set<String> = [], initialize: Bool = false) -> StreamableRouter {
        StreamableRouter(
            policy: StreamableHTTPPolicy(origins: OriginPolicy(allowed: origins)),
            isInitialize: { _ in initialize })
    }

    // MARK: - T-14

    @Test("T-14 a POST is answered with JSON, or with a stream when the client accepts one")
    func jsonOrEventStream() {
        let policy = StreamableHTTPPolicy()
        #expect(policy.responseKind(accept: nil) == .json)
        #expect(policy.responseKind(accept: "application/json") == .json)
        #expect(policy.responseKind(accept: "text/event-stream") == .eventStream)
        #expect(policy.responseKind(accept: "application/json, text/event-stream") == .eventStream,
                "a client that accepts both is given the stream, which can carry more than one message")

        let head = StreamableRequestHead(method: "POST", accept: "text/event-stream", sessionID: "s1")
        #expect(Self.router().action(for: head) == .openStream(session: "s1", replayFrom: nil))
        #expect(Self.router().action(for: StreamableRequestHead(method: "POST", sessionID: "s1")) == .respondJSON(session: "s1"))
    }

    // MARK: - T-15

    @Test("T-15 every request after initialize carries a session id, and initialize is the one exception")
    func sessionRequired() async throws {
        let withoutSession = StreamableRequestHead(method: "POST")
        #expect(Self.router().action(for: withoutSession) == .refuse(status: 404, reason: "Mcp-Session-Id is required after initialize"))
        #expect(Self.router(initialize: true).action(for: withoutSession) == .respondJSON(session: nil))

        let table = SessionTable()
        let id = await table.open(revision: .v2025_03_26)
        #expect(try await table.touch(id) == id)
        await #expect(throws: StreamableRefusal.sessionRequired) { try await table.touch(nil) }
        let unknown = SessionID(value: "nope")
        await #expect(throws: StreamableRefusal.unknownSession("nope")) { try await table.touch(unknown) }
    }

    // MARK: - T-16

    @Test("T-16 events carry ids, and Last-Event-ID replays only what came after")
    func eventIDsAndReplay() async {
        let session = SessionID()
        let log = ReplayLog()
        let first = await log.append(Data("one".utf8), to: session)
        let second = await log.append(Data("two".utf8), to: session)
        let third = await log.append(Data("three".utf8), to: session)
        let issuedIDs: [Int] = [first.id, second.id, third.id]
        #expect(issuedIDs == [1, 2, 3], "the ids a stream hands out are consecutive from one")

        let afterFirst = await log.events(for: session, after: 1)
        #expect(afterFirst?.map(\.id) == [2, 3])
        #expect(await log.events(for: session, after: nil)?.count == 3)
        #expect(await log.events(for: session, after: 3)?.isEmpty == true)

        #expect(await log.events(for: SessionID(), after: nil)?.isEmpty == true, "another session reads nothing")

        let policy = StreamableHTTPPolicy()
        #expect(policy.lastEventID(from: "2") == 2)
        #expect(policy.lastEventID(from: "not-a-number") == nil)
        let head = StreamableRequestHead(method: "GET", accept: "text/event-stream", sessionID: "s1", lastEventID: "2")
        #expect(Self.router().action(for: head) == .openStream(session: "s1", replayFrom: 2))
    }

    @Test("T-16a an id the log has dropped is answered with a fresh stream, not a silent gap")
    func droppedReplayIsReported() async {
        let session = SessionID()
        let log = ReplayLog(capacity: 2, window: 300)
        for text in ["a", "b", "c", "d"] { await log.append(Data(text.utf8), to: session) }
        #expect(await log.count == 2, "the log stays bounded")
        #expect(await log.events(for: session, after: 1) == nil, "an id older than the window cannot be served")
    }

    // MARK: - T-17

    @Test("T-17 a foreign Origin is refused, an allowed one passes, and a request with none is not a browser")
    func foreignOriginRefused() {
        let policy = OriginPolicy(allowed: ["https://app.example.test"])
        #expect(throws: StreamableRefusal.foreignOrigin("https://evil.example.test")) {
            try policy.check(origin: "https://evil.example.test")
        }
        #expect(throws: Never.self) { try policy.check(origin: "https://APP.example.test") }
        #expect(throws: Never.self) { try policy.check(origin: nil) }
        #expect(throws: StreamableRefusal.foreignOrigin("https://app.example.test")) {
            try OriginPolicy().check(origin: "https://app.example.test")
        }

        let head = StreamableRequestHead(method: "POST", origin: "https://evil.example.test", sessionID: "s1")
        #expect(Self.router(origins: ["https://app.example.test"]).action(for: head)
                == .refuse(status: 403, reason: "origin https://evil.example.test is not allowed"))
    }

    // MARK: - T-18

    @Test("T-18 the default bind is loopback, and anything else needs TLS")
    func bindPolicy() {
        #expect(BindPolicy().isLoopback)
        #expect(throws: Never.self) { try BindPolicy().validate() }
        #expect(throws: Never.self) { try BindPolicy(host: "0.0.0.0", usesTLS: true).validate() }
        #expect(throws: StreamableRefusal.plainBindNotLoopback("0.0.0.0")) {
            try BindPolicy(host: "0.0.0.0").validate()
        }
        #expect(throws: StreamableRefusal.plainBindNotLoopback("node.example.test")) {
            try BindPolicy(host: "node.example.test").validate()
        }
    }

    // MARK: - T-19

    @Test("T-19 the session table is bounded and says why a session went away")
    func sessionTableBounded() async throws {
        let table = SessionTable(capacity: 2, idleTimeout: 60)
        let now = Date()
        let first = await table.open(revision: .v2025_03_26, now: now)
        _ = await table.open(revision: .v2025_03_26, now: now.addingTimeInterval(1))
        _ = await table.open(revision: .v2025_03_26, now: now.addingTimeInterval(2))
        #expect(await table.count == 2, "the table stays at its capacity")
        #expect(await table.evictionReason(first) == .capacity)
        await #expect(throws: StreamableRefusal.sessionEvicted(first.value, .capacity)) {
            try await table.touch(first, now: now.addingTimeInterval(3))
        }

        let idle = SessionTable(idleTimeout: 10)
        let stale = await idle.open(revision: .v2025_03_26, now: now)
        await #expect(throws: StreamableRefusal.sessionEvicted(stale.value, .expired)) {
            try await idle.touch(stale, now: now.addingTimeInterval(60))
        }

        let closing = SessionTable()
        let open = await closing.open(revision: .v2025_03_26)
        await closing.close(open)
        #expect(await closing.evictionReason(open) == .closed, "a closed session is not confused with an expired one")
    }

    // MARK: - T-20

    @Test("T-20 the replay window outlives the client's back-off ceiling")
    func replayWindowOutlivesBackoff() {
        let backoffCeiling: TimeInterval = 60
        #expect(ReplayLog(window: 300).outlives(backoffCeiling: backoffCeiling),
                "a client that waits the maximum before reconnecting must still be replayable")
        #expect(!ReplayLog(window: 30).outlives(backoffCeiling: backoffCeiling))
    }

    // MARK: - T-20a

    @Test("T-20a the target compiles on Linux: no Apple-only import, and the revision carries the transport")
    func portableAndRevisioned() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        precondition(FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path),
                     "run through kagami from the package root")
        let target = root.appending(path: "Sources").appending(path: "SwiftMCPHTTPServer")
        let files = (FileManager.default.enumerator(at: target, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "swift" }
        #expect(files.count >= 4)
        let banned = ["import Darwin", "import AppKit", "import UIKit", "import Network", "URLSession"]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for symbol in banned {
                #expect(!text.split(separator: "\n").contains { $0.hasPrefix(symbol) },
                        "\(file.lastPathComponent) names \(symbol), which Linux does not have")
            }
        }
        #expect(MCPProtocolRevision.v2025_03_26.supportsStreamableHTTP)
        #expect(!MCPProtocolRevision.v2024_11_05.supportsStreamableHTTP)
        #expect(MCPProtocolRevision.default == .v2024_11_05, "an existing stdio client keeps its revision")
    }

    @Test("T-20b a revision without Streamable HTTP is refused with upgrade-required")
    func oldRevisionRefused() {
        let head = StreamableRequestHead(method: "POST", sessionID: "s1", revision: "2024-11-05")
        #expect(Self.router().action(for: head) == .refuse(status: 426, reason: "revision 2024-11-05 has no Streamable HTTP"))
        #expect(Self.router().action(for: StreamableRequestHead(method: "POST", sessionID: "s1", revision: "2025-03-26")) == .respondJSON(session: "s1"))
    }
}

// MARK: - T-21: the revision ladder

/// The published MCP revisions, and the one property that changes the transport's shape.
@Suite("protocol revisions")
struct MCPProtocolRevisionLadderTests {
    @Test("T-21 every published revision is declared, in order, and the newest is 2026-07-28")
    func ladderIsComplete() {
        #expect(MCPProtocolRevision.allCases.map(\.rawValue) == [
            "2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25", "2026-07-28",
        ])
        #expect(MCPProtocolRevision.allCases.last == .v2026_07_28)
        // WHY: the ladder lists what is PUBLISHED; the policy's set lists what is SERVED, and is narrower.
        #expect(!StreamableHTTPPolicy.defaultSupportedRevisions.contains(.v2026_07_28))
    }

    @Test("T-21a Streamable HTTP starts at 2025-03-26 and never turns off again")
    func streamableFromItsIntroduction() {
        #expect(!MCPProtocolRevision.v2024_11_05.supportsStreamableHTTP)
        for revision in MCPProtocolRevision.allCases where revision >= .v2025_03_26 {
            #expect(revision.supportsStreamableHTTP, "\(revision.rawValue) must keep Streamable HTTP")
        }
    }

}

// MARK: - T-22: a revision we do not implement is refused, over real HTTP

@Suite("unsupported revision over HTTP")
struct UnsupportedRevisionOverHTTPTests {
    @Test("T-22 a 2026-07-28 client is refused 426 naming what the server serves, not 400 for a missing session")
    func statelessRevisionIsRefusedCleanly() async throws {
        // WHY: the default OriginPolicy refuses every origin, so without this the answer is 403, not the 426.
        let policy = StreamableHTTPPolicy(origins: OriginPolicy(allowed: ["http://127.0.0.1"]))
        let server = StreamableHTTPServer(router: StreamableRouter(policy: policy))
        let running = try await server.start(on: BindPolicy(port: 0))
        defer { Task { try? await running.shutdown() } }

        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(running.port)/mcp")))
        request.httpMethod = "POST"
        request.setValue("http://127.0.0.1", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(MCPProtocolRevision.v2026_07_28.rawValue, forHTTPHeaderField: "MCP-Protocol-Version")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)

        let (body, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        #expect(status == 426, "a revision the server does not implement must be refused 426, not 403 or 400")

        let text = try #require(String(bytes: body, encoding: .utf8), "the refusal body must be UTF-8 text")
        #expect(text.contains("2026-07-28"), "the refusal must name the revision it rejected")
        #expect(text.contains("2025-03-26"), "the refusal must name what the server does serve")
        print("T-22 refusal: status \(status), body \(text)")
    }

    @Test("T-22a every supported revision passes the version check")
    func supportedRevisionsPass() throws {
        let policy = StreamableHTTPPolicy()
        for revision in policy.supportedRevisions {
            #expect(throws: Never.self) { try policy.checkRevision(revision.rawValue) }
        }
    }
}
