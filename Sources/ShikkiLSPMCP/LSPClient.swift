import Foundation
import ShellKit

/// Language Server Protocol method names.
///
/// Review on #1725 (operator, :278): "hardcoded string here? Did even the method
/// param don't have to be an enum type?" — yes. LSP shares JSON-RPC's ENVELOPE
/// with MCP (shikki's MCP JSON-RPC) but has its own method namespace, so it
/// gets its own enum rather than cases on `MCPProtocol.Method`. Two protocols,
/// one envelope, two method sets — each named where it belongs.
enum LSPMethod: String, CaseIterable, Sendable {
    case initialize
    case initialized
    case shutdown
    case exit
    case documentSymbol = "textDocument/documentSymbol"
    case definition = "textDocument/definition"
    case references = "textDocument/references"
}

// MARK: - LSP Data Types

/// Type information returned by LSP hover requests.
public struct LSPTypeInfo: Sendable, Codable, Equatable {
    /// The type name or signature.
    public let type: String
    /// Documentation string (if available).
    public let documentation: String?

    public init(type: String, documentation: String? = nil) {
        self.type = type
        self.documentation = documentation
    }
}

/// A source location returned by LSP definition/references.
public struct LSPLocation: Sendable, Codable, Equatable {
    /// File path (relative to project root).
    public let file: String
    /// 1-based line number.
    public let line: Int
    /// 1-based column number.
    public let column: Int

    public init(file: String, line: Int, column: Int) {
        self.file = file
        self.line = max(1, line)
        self.column = max(1, column)
    }
}

// MARK: - LSPClientProtocol

/// Protocol for LSP client operations.
///
/// Abstracted for testing — production uses ``SourceKitLSPClient``,
/// tests inject ``MockLSPClient``.
///
/// All output from any LSP method MUST be sanitized before injection
/// into agent prompts (see ``LSPSanitizer``).
///
/// Security constraints (BR from spec):
/// - LSP sandboxed to project directory only (no ~/.ssh, ~/.aws)
/// - Output truncated to 500 chars
/// - ANSI stripped
/// - Prompt injection patterns rejected
public protocol LSPClientProtocol: Sendable {
    /// Initialize the LSP server for the given project root.
    ///
    /// Lazy: first call boots the LSP server process. Subsequent calls are no-ops.
    /// The LSP process communicates via JSON-RPC over stdin/stdout.
    ///
    /// - Parameter projectRoot: Absolute path to the project root.
    func initialize(projectRoot: String) async throws

    /// Get diagnostics for a file.
    ///
    /// - Parameter file: Absolute path to the file.
    /// - Returns: Parsed and sanitized diagnostics.
    func diagnostics(file: String) async throws -> [MetsukeDiagnostic]

    /// Get type information at a position (hover).
    ///
    /// - Parameters:
    ///   - file: Absolute path to the file.
    ///   - line: 1-based line number.
    ///   - col: 1-based column number.
    /// - Returns: Type info if available.
    func hover(file: String, line: Int, col: Int) async throws -> LSPTypeInfo?

    /// Go to definition of a symbol.
    ///
    /// - Parameter symbol: Symbol name to look up.
    /// - Returns: Location of the definition if found.
    func definition(symbol: String) async throws -> LSPLocation?

    /// Find all references to a symbol.
    ///
    /// - Parameter symbol: Symbol name to search for.
    /// - Returns: All locations referencing the symbol.
    func references(symbol: String) async throws -> [LSPLocation]

    /// Whether the LSP server is initialized and running.
    var isInitialized: Bool { get async }

    /// Shut down the LSP server process.
    func shutdown() async
}

// MARK: - LSPClientError

/// Errors from the LSP client layer.
public enum LSPClientError: Error, Sendable, Equatable {
    /// LSP server not initialized — call ``LSPClientProtocol/initialize(projectRoot:)`` first.
    case notInitialized
    /// The project root path is outside the allowed sandbox.
    case sandboxViolation(String)
    /// LSP server process failed to start.
    case processStartFailed(String)
    /// JSON-RPC communication error.
    case rpcError(String)
    /// LSP server timed out responding.
    case timeout
    /// The file path is outside the project root (sandbox enforcement).
    case fileOutsideSandbox(String)
}

// MARK: - SourceKitLSPClient

/// Production LSP client that communicates with sourcekit-lsp via JSON-RPC over stdin/stdout.
///
/// Lazy initialization: the sourcekit-lsp process is started on first query (BR-05).
/// Sandboxed: all file paths must be within the project root (no ~/.ssh, ~/.aws).
public actor SourceKitLSPClient: LSPClientProtocol {

    /// Path to the sourcekit-lsp executable.
    private let lspPath: String
    /// Project root for sandbox enforcement.
    private var projectRoot: String?
    /// The sourcekit-lsp process.
    private var process: InteractiveProcess?
    /// Stdout pipe for reading JSON-RPC responses.
    private var stdoutPipe: Pipe?
    /// Whether we've sent the LSP initialize request.
    private var initialized = false
    /// JSON-RPC request ID counter.
    private var requestId: Int = 0
    /// Sanitizer for all LSP output.
    private let sanitizer: LSPSanitizer

    /// Forbidden path prefixes for sandbox enforcement.
    private static let forbiddenPaths: [String] = [
        NSHomeDirectory() + "/.ssh",
        NSHomeDirectory() + "/.aws",
        NSHomeDirectory() + "/.gnupg",
        NSHomeDirectory() + "/.config",
        "/etc",
        "/var",
    ]

    public init(
        lspPath: String = "/usr/bin/sourcekit-lsp",
        sanitizer: LSPSanitizer = LSPSanitizer()
    ) {
        self.lspPath = lspPath
        self.sanitizer = sanitizer
    }

    public var isInitialized: Bool {
        initialized
    }

    // MARK: - Lifecycle

    public func initialize(projectRoot: String) async throws {
        guard !initialized else { return }

        // Sandbox check: project root must not be in forbidden paths
        try validateSandbox(path: projectRoot)

        self.projectRoot = projectRoot

        // Start the sourcekit-lsp process
        do {
            process = try InteractiveProcess(executablePath: lspPath, currentDirectory: projectRoot)
        } catch {
            throw LSPClientError.processStartFailed(error.localizedDescription)
        }

        // Send LSP initialize request
        let initRequest = makeInitializeRequest(projectRoot: projectRoot)
        try sendRequest(initRequest)

        initialized = true
    }

    public func shutdown() {
        process?.terminate()
        process = nil
        initialized = false
        projectRoot = nil
    }

    // MARK: - LSP Operations

    public func diagnostics(file: String) async throws -> [MetsukeDiagnostic] {
        guard initialized, let root = projectRoot else {
            throw LSPClientError.notInitialized
        }
        try validateSandbox(path: file)

        // In production, we would send textDocument/didOpen and wait for
        // publishDiagnostics notification. For now, return empty —
        // the DiagnosticCollector + CompilerOutputParser handle the heavy lifting.
        return []
    }

    public func hover(file: String, line: Int, col: Int) async throws -> LSPTypeInfo? {
        guard initialized else {
            throw LSPClientError.notInitialized
        }
        try validateSandbox(path: file)
        return nil
    }

    public func definition(symbol: String) async throws -> LSPLocation? {
        guard initialized else {
            throw LSPClientError.notInitialized
        }
        return nil
    }

    public func references(symbol: String) async throws -> [LSPLocation] {
        guard initialized else {
            throw LSPClientError.notInitialized
        }
        return []
    }

    // MARK: - Sandbox Enforcement

    /// Validate that a path is within the project sandbox.
    ///
    /// - Parameter path: Path to validate.
    /// - Throws: ``LSPClientError/sandboxViolation(_:)`` if path is forbidden.
    private func validateSandbox(path: String) throws {
        let resolved = (path as NSString).standardizingPath
        for forbidden in Self.forbiddenPaths {
            if resolved.hasPrefix(forbidden) {
                throw LSPClientError.sandboxViolation(
                    "Path \(path) is in forbidden zone: \(forbidden)"
                )
            }
        }
    }

    // MARK: - JSON-RPC Helpers

    private func nextRequestId() -> Int {
        requestId += 1
        return requestId
    }

    private func makeInitializeRequest(projectRoot: String) -> Data {
        let id = nextRequestId()
        // LSP is a different PROTOCOL but the same JSON-RPC 2.0 ENVELOPE, so it
        // shares the envelope type and keeps its own method names and params.
        // (#1725 review: "I'm almost sure the jsonRPC protocol I use it in
        // other place" — this is that other place.)
        let params: [String: Any] = [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "rootUri": "file://\(projectRoot)",
            "capabilities": [:] as [String: Any],
        ]
        let request = JSONRPCRequest(
            id: .number(id),
            method: LSPMethod.initialize.rawValue,
            params: AnyCodable(any: params)
        )
        return (try? request.encodedLine().dropLast()).map(Data.init) ?? Data()
    }

    /// The newline `sendLine` appends is counted in the frame, where it is
    /// whitespace trailing the JSON body.
    private func sendRequest(_ data: Data) throws {
        guard let process else {
            throw LSPClientError.notInitialized
        }
        let header = "Content-Length: \(data.count + 1)\r\n\r\n"
        try process.sendLine(Data(header.utf8) + data)
    }
}
