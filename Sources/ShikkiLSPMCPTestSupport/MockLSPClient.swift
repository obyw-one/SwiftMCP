import Foundation
import ShikkiLSPMCP

/// Mock LSP client for testing — no real sourcekit-lsp process.
///
/// Allows tests to inject predetermined responses for each LSP operation.
public final class MockLSPClient: LSPClientProtocol, @unchecked Sendable {
    private var _isInitialized = false
    private var _projectRoot: String?
    private let _diagnostics: [String: [MetsukeDiagnostic]]
    private let _hoverResult: LSPTypeInfo?
    private let _definitionResult: LSPLocation?
    private let _referencesResult: [LSPLocation]
    private let shouldThrowOnInit: Bool
    public private(set) var initializeCallCount = 0
    public private(set) var diagnosticsCallCount = 0
    public private(set) var shutdownCallCount = 0

    public init(
        diagnostics: [String: [MetsukeDiagnostic]] = [:],
        hoverResult: LSPTypeInfo? = nil,
        definitionResult: LSPLocation? = nil,
        referencesResult: [LSPLocation] = [],
        shouldThrowOnInit: Bool = false
    ) {
        _diagnostics = diagnostics
        _hoverResult = hoverResult
        _definitionResult = definitionResult
        _referencesResult = referencesResult
        self.shouldThrowOnInit = shouldThrowOnInit
    }

    public var isInitialized: Bool {
        get async { _isInitialized }
    }

    public func initialize(projectRoot: String) async throws {
        initializeCallCount += 1
        if shouldThrowOnInit {
            throw LSPClientError.processStartFailed("Mock failure")
        }
        _projectRoot = projectRoot
        _isInitialized = true
    }

    public func diagnostics(file: String) async throws -> [MetsukeDiagnostic] {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        diagnosticsCallCount += 1
        return _diagnostics[file] ?? []
    }

    public func hover(file: String, line: Int, col: Int) async throws -> LSPTypeInfo? {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        return _hoverResult
    }

    public func definition(symbol: String) async throws -> LSPLocation? {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        return _definitionResult
    }

    public func references(symbol: String) async throws -> [LSPLocation] {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        return _referencesResult
    }

    public func shutdown() async {
        shutdownCallCount += 1
        _isInitialized = false
    }
}
