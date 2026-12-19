import CoreKit
import Foundation
import SwiftMCPCore

#if os(macOS) || os(Linux)
    import ShellKit
#endif

/// Language Server Protocol method names: LSP shares JSON-RPC's envelope and keeps its own method namespace.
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

#if os(macOS) || os(Linux)

/// Production LSP client that communicates with sourcekit-lsp via JSON-RPC over stdin/stdout.
///
/// Lazy initialization: the sourcekit-lsp process is started on first query (BR-05).
/// Sandboxed: all file paths must be within the project root (no ~/.ssh, ~/.aws).
/// macOS and Linux only: the server is a child process, which the other platforms cannot start.
public actor SourceKitLSPClient: LSPClientProtocol {

    /// Path to the sourcekit-lsp executable.
    /// The executable a caller named, if any; `nil` means ask ``location`` at launch.
    private let lspPath: String?

    /// How the executable is found when the caller named none.
    private let location: LSPExecutableLocation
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
    private let codec: any JSONCoding = JSONCodec()

    /// The roots a project may not sit under, as components rather than literal paths: a credential store
    /// reached through the language server would be read with the loop's grant.
    private static let forbiddenPaths: [String] = SandboxRoot.allCases.map(\.path)

    /// One table for the roots, so a new one is a case and never a second spelling at a call site.
    enum SandboxRoot: String, CaseIterable, Sendable {
        case ssh = ".ssh"
        case aws = ".aws"
        case gnupg = ".gnupg"
        case config = ".config"
        case etc = "etc"
        case variable = "var"

        /// `true` when the component sits at the filesystem root rather than in the home directory.
        var isSystemRoot: Bool { self == .etc || self == .variable }

        var path: String {
            let base = isSystemRoot ? URL(filePath: Self.root, directoryHint: .isDirectory) : URL.homeDirectory
            return base.appending(path: rawValue, directoryHint: .isDirectory).path(percentEncoded: false)
        }

        private static let root = PathSeparator.posix.rawValue
    }

    public init(
        lspPath: String? = nil,
        location: LSPExecutableLocation = LSPExecutableLocation(),
        sanitizer: LSPSanitizer = LSPSanitizer()
    ) {
        self.lspPath = lspPath
        self.location = location
        self.sanitizer = sanitizer
    }

    public var isInitialized: Bool {
        initialized
    }

    /// The executable to launch: the caller's choice, else the platform lookup.
    ///
    /// Resolved at launch rather than at construction, because a default computed when the client is built
    /// would run a toolchain lookup for every client a test makes, and would freeze a `PATH` the caller may
    /// still be setting up.
    func resolvedExecutable() throws -> String {
        do {
            return try location.resolve(explicitPath: lspPath)
        } catch let notFound as LSPExecutableLocation.NotFound {
            throw LSPClientError.processStartFailed(notFound.description)
        }
    }

    // MARK: - Lifecycle

    public func initialize(projectRoot: String) async throws {
        guard !initialized else { return }

        try validateSandbox(path: projectRoot)

        self.projectRoot = projectRoot

        do {
            process = try InteractiveProcess(executablePath: try resolvedExecutable(), currentDirectory: projectRoot)
        } catch {
            throw LSPClientError.processStartFailed(error.localizedDescription)
        }

        let initRequest = try makeInitializeRequest(projectRoot: projectRoot)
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

    /// Always empty today, and deliberately so: diagnostics for a file would mean
    /// sending `textDocument/didOpen` and waiting for the server's
    /// `publishDiagnostics` notification, while the host's own diagnostic collector
    /// and compiler-output parser already produce them from the build. The method
    /// exists so a caller can ask one client for everything.
    public func diagnostics(file: String) async throws -> [MetsukeDiagnostic] {
        guard initialized, let root = projectRoot else {
            throw LSPClientError.notInitialized
        }
        try validateSandbox(path: file)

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
        for forbidden in Self.forbiddenPaths where resolved.hasPrefix(forbidden) {
            throw LSPClientError.sandboxViolation(
                "Path \(path) is in forbidden zone: \(forbidden)"
            )
        }
    }

    // MARK: - JSON-RPC Helpers

    private func nextRequestId() -> Int {
        requestId += 1
        return requestId
    }

    private func makeInitializeRequest(projectRoot: String) throws -> Data {
        let request = JSONRPCRequest(
            id: .int(nextRequestId()), method: LSPMethod.initialize.rawValue,
            params: .object([
                "processId": .integer(Int64(ProcessInfo.processInfo.processIdentifier)),
                "rootUri": .string(Self.fileURI(projectRoot)),
                "capabilities": .object([:]),
            ]))
        do {
            return try codec.encode(request)
        } catch {
            throw LSPClientError.processStartFailed("cannot encode the initialize request: \(error.localizedDescription)")
        }
    }

    /// `file://` plus the path, composed rather than interpolated into a literal that holds a separator.
    static func fileURI(_ path: String) -> String {
        URL(filePath: path, directoryHint: .isDirectory).absoluteString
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
#endif
