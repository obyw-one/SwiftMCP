// ResultPointer.swift — a bulky result waits outside the context and travels as a pointer.
//
// Lifted from shikki-chat-mcp's private Pointer/ (spec 79ab96de W5) so every SwiftMCP server
// gets the saving, not just the gateway that happened to write it.
//
// TWO DELIBERATE CHANGES ON THE WAY OVER.
//
// The store is a PROTOCOL, not CoreKit's `AsyncCacheRepository`, which would have put CoreKit's
// cache stack on the dependency list of every consumer that merely wants the gate. The
// CoreKit-backed implementation stays with the consumer that wants that backing.
//
// And it lives in CORE, not Server, although the spec placed it in Server. The consumer that
// needs it most is shikki-chat-mcp, a GATEWAY that deliberately depends on SwiftMCPCore alone:
// "transports belong to the downstream binary that hosts this gateway; only the shared
// vocabulary lives here." A result pointer is shared vocabulary — it needs `JSONValue`, the
// `MCPTool` protocol and a hash, and nothing a transport owns. Shipped in Server it would have
// been unreachable by the one repo W6 asks to delete its private copy, which is the kind of
// mistake that only shows up when the consumption is actually attempted.

import enum CoreKit.ContentHash
import struct CoreKit.DoctorFinding
import enum CoreKit.JSONValue
import Foundation

// MARK: - Pointer identity

/// A stored result's id: `res_` + 16 hex of the content's SHA-256, so the same payload is always
/// the same pointer and storing it twice costs one entry.
public enum ResultPointer: Sendable {
    public static let prefix = "res_"

    public static func id(for text: String) -> String {
        prefix + hexDigest(of: text, bytes: 8)
    }

    /// Lowercase-hex SHA-256 of `text`, truncated to its first `bytes` bytes.
    ///
    /// Hashing goes through `CoreKit.ContentHash`, the fleet's one content-hashing
    /// surface, whose own documentation says consumers use it "never CryptoKit/Crypto
    /// directly". This type imported CryptoKit, which does not exist on Linux, and
    /// that is what failed SwiftMCP's build-linux step with `no such module`.
    ///
    /// The output is unchanged by that move: both encode lowercase hex through
    /// `String(format: "%02x")`, so the first `bytes` digest BYTES are exactly the
    /// first `2 * bytes` hex CHARACTERS.
    static func hexDigest(of text: String, bytes: Int) -> String {
        String(ContentHash.sha256(text).prefix(bytes * 2))
    }

    /// True only for ids this type mints.
    ///
    /// The store is keyed by this id and a file-backed store turns it into a path, so an id that
    /// is not checked is a path-traversal hole. Validating at the door means a backing does not
    /// have to be trusted to sanitise.
    public static func isValid(_ id: String) -> Bool {
        guard id.hasPrefix(prefix) else { return false }
        let hex = id.dropFirst(prefix.count)
        return hex.count == 16 && hex.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

// MARK: - Store

/// Where bulky results wait. One call each way, so any cache or directory can back it.
public protocol ResultStore: Sendable {
    func save(_ id: String, text: String) async throws
    /// The stored text, or nil when the id was never stored or has lapsed.
    func load(_ id: String) async throws -> String?
}

/// An in-memory store, for a server that wants the gate without choosing a backing — and for
/// tests, which must not reach a disk to prove a pointer round-trips.
public actor InMemoryResultStore: ResultStore {
    private var entries: [String: String] = [:]

    public init() {}

    public func save(_ id: String, text: String) async throws { entries[id] = text }
    public func load(_ id: String) async throws -> String? { entries[id] }
}

// MARK: - Policy

/// When a result is too bulky to travel through a model's context.
public struct PointerPolicy: Sendable, Equatable {
    public static let defaultThresholdBytes = 4096
    public static let defaultHeadCharacters = 512

    public let thresholdBytes: Int
    public let headCharacters: Int

    public init(
        thresholdBytes: Int = PointerPolicy.defaultThresholdBytes,
        headCharacters: Int = PointerPolicy.defaultHeadCharacters
    ) {
        self.thresholdBytes = thresholdBytes
        self.headCharacters = headCharacters
    }

    /// Zero disables the gate, which is the documented off switch rather than a separate flag.
    public var isEnabled: Bool { thresholdBytes > 0 }
}

// MARK: - The gate

/// Replaces a bulky tool result with head + pointer + the call that retrieves the rest.
///
/// FAILS OPEN, everywhere. A store that refuses, a result it cannot read, an id it cannot mint:
/// every one of them returns the ORIGINAL result. The gate is an optimisation, and an
/// optimisation that can lose a caller's answer is a bug with a reason attached.
public struct PointerGate: Sendable {
    private let policy: PointerPolicy
    private let store: any ResultStore
    private let retrievalToolName: String
    private let log: @Sendable (String) -> Void

    /// - Parameter retrievalToolName: the name of the tool that reads a pointer back ON THIS
    ///   SERVER. A gateway that namespaces its tools serves `chat.fetch_result`, not
    ///   `fetch_result`, and an envelope naming a tool the server does not have sends a model to
    ///   a call that cannot succeed — so the name is the caller's to state, not this type's to
    ///   assume.
    public init(
        policy: PointerPolicy = PointerPolicy(),
        store: any ResultStore,
        retrievalToolName: String = FetchResultTool.name,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.policy = policy
        self.store = store
        self.retrievalToolName = retrievalToolName
        self.log = log
    }

    /// The call that fetches a stored payload — one spelling, used in the envelope and nowhere
    /// else, so the text a model is told to send is the text the tool accepts.
    public static func retrievalCommand(id: String, tool: String = FetchResultTool.name) -> String {
        #"\#(tool) {"id": "\#(id)"}"#
    }

    public func apply(toolName: String, result: JSONValue) async -> JSONValue {
        guard policy.isEnabled, let text = Self.pureText(of: result) else { return result }
        let size = text.utf8.count
        guard size > policy.thresholdBytes else { return result }
        let id = ResultPointer.id(for: text)
        do {
            try await store.save(id, text: text)
        } catch {
            log("pointer gate failed open for \(toolName) (\(size) bytes): \(error)")
            return result
        }
        let envelope = """
            [\(toolName): \(size) bytes stored, not inlined]
            head: \(String(text.prefix(policy.headCharacters)))
            pointer: \(id)
            retrieve: \(Self.retrievalCommand(id: id, tool: retrievalToolName))
            """
        return ToolResultBuilder.success(envelope)
    }

    /// The text of a successful, all-text result; nil for an error or any non-text block.
    ///
    /// An image or a resource block passes through untouched: the gate stores text, and a head
    /// of something that is not text would be nonsense.
    static func pureText(of result: JSONValue) -> String? {
        guard let envelope = result.objectValue,
              envelope["isError"]?.boolValue != true,
              let blocks = envelope["content"]?.arrayValue, !blocks.isEmpty,
              blocks.allSatisfy({ $0.objectValue?["type"]?.stringValue == "text" })
        else { return nil }
        return blocks.compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n")
    }
}

// MARK: - Wrapping a tool

/// Wraps a tool so its result goes through the gate. Name, summary, description and schema are
/// the wrapped tool's: a gated tool is the same tool, and a caller cannot tell from the catalogue.
public struct PointerGatedTool<Base: MCPTool>: MCPTool {
    public static var name: String { Base.name }
    public static var description: String { Base.description }
    public static var summary: String { Base.summary }
    public static var inputSchema: JSONValue { Base.inputSchema }
    public static var capability: MCPToolCapability { Base.capability }

    private let base: Base
    private let gate: PointerGate

    public init(_ base: Base, gate: PointerGate) {
        self.base = base
        self.gate = gate
    }

    public func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
        await gate.apply(toolName: Base.name, result: try await base.handle(params, context: context))
    }

    public func doctor() async throws -> [DoctorFinding] { try await base.doctor() }
    public func teardown() async { await base.teardown() }
}

// MARK: - fetch_result

/// Reading a stored payload back: the whole body of `fetch_result`, callable on its own.
///
/// Extracted because a gateway cannot always adopt the tool: its tools are namespaced, so it
/// must serve `chat.fetch_result` and renaming that would break every client it has. What it
/// needs to stop duplicating is the LOGIC — the id check, the three failure modes, the window —
/// not the thirty-line shell. So the shell is the thing it keeps, and this is the thing it calls.
public enum ResultFetch: Sendable {

    /// - Parameter toolName: the serving tool's own name, used only to prefix its errors, so a
    ///   refusal names the tool the caller actually invoked.
    public static func answer(
        arguments: JSONValue?, store: any ResultStore, toolName: String = FetchResultTool.name
    ) async -> JSONValue {
        let fields = arguments?.objectValue ?? [:]
        guard let id = fields["id"]?.stringValue else {
            return ToolResultBuilder.error("\(toolName): 'id' is required")
        }
        guard ResultPointer.isValid(id) else {
            return ToolResultBuilder.error(
                "\(toolName): '\(id)' is not a pointer id (expected res_ + 16 hex)")
        }
        let stored: String?
        do { stored = try await store.load(id) } catch {
            return ToolResultBuilder.error("\(toolName): could not read '\(id)': \(error)")
        }
        guard let text = stored else {
            return ToolResultBuilder.error(
                "\(toolName): no stored result for '\(id)' (never stored, or it has expired)")
        }
        let offset = max(0, fields["offset"]?.intValue ?? 0)
        let length = max(0, fields["length"]?.intValue ?? text.count)
        return ToolResultBuilder.success(String(text.dropFirst(offset).prefix(length)))
    }

    /// The arguments every spelling of this tool takes.
    public static let inputSchema: JSONValue = .object([
        "type": .string("object"),
        "required": .array([.string("id")]),
        "properties": .object([
            "id": .object([
                "type": .string("string"),
                "description": .string("The pointer id a bulky result came back with."),
            ]),
            "offset": .object([
                "type": .string("integer"),
                "description": .string("The first character wanted: default 0."),
            ]),
            "length": .object([
                "type": .string("integer"),
                "description": .string("How many characters from there: default all of the rest."),
            ]),
        ]),
    ])
}

/// `fetch_result` — returns a stored payload by id, by window. Never gated: it would loop.
public struct FetchResultTool: MCPTool {
    public static let name = "fetch_result"
    public static let summary = "Read a stored bulky result by its pointer id, optionally windowed."
    public static let description = """
        Returns the payload a previous tool stored instead of inlining it. Give the pointer id \
        the bulky result came back with. `offset` is the first character wanted (default 0) and \
        `length` how many from there (default all of the rest), so a large payload is read in \
        windows rather than in one piece.
        """
    public static let capability: MCPToolCapability = .read
    public static let inputSchema: JSONValue = ResultFetch.inputSchema

    private let store: any ResultStore

    public init(store: any ResultStore) { self.store = store }

    public func handle(_ params: JSONValue?, context _: MCPContext) async throws -> JSONValue {
        await ResultFetch.answer(arguments: params, store: store, toolName: Self.name)
    }
}
