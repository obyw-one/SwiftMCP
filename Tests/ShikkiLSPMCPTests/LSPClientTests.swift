import Foundation
import Testing
@testable import ShikkiLSPMCP

// MARK: - MockLSPClient

/// Mock LSP client for testing — no real sourcekit-lsp process.
///
/// Allows tests to inject predetermined responses for each LSP operation.
final class MockLSPClient: LSPClientProtocol, @unchecked Sendable {
    private var _isInitialized = false
    private var _projectRoot: String?
    private let _diagnostics: [String: [MetsukeDiagnostic]]
    private let _hoverResult: LSPTypeInfo?
    private let _definitionResult: LSPLocation?
    private let _referencesResult: [LSPLocation]
    private let shouldThrowOnInit: Bool
    private(set) var initializeCallCount = 0
    private(set) var diagnosticsCallCount = 0
    private(set) var shutdownCallCount = 0

    init(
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

    var isInitialized: Bool {
        get async { _isInitialized }
    }

    func initialize(projectRoot: String) async throws {
        initializeCallCount += 1
        if shouldThrowOnInit {
            throw LSPClientError.processStartFailed("Mock failure")
        }
        _projectRoot = projectRoot
        _isInitialized = true
    }

    func diagnostics(file: String) async throws -> [MetsukeDiagnostic] {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        diagnosticsCallCount += 1
        return _diagnostics[file] ?? []
    }

    func hover(file: String, line: Int, col: Int) async throws -> LSPTypeInfo? {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        return _hoverResult
    }

    func definition(symbol: String) async throws -> LSPLocation? {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        return _definitionResult
    }

    func references(symbol: String) async throws -> [LSPLocation] {
        guard _isInitialized else { throw LSPClientError.notInitialized }
        return _referencesResult
    }

    func shutdown() async {
        shutdownCallCount += 1
        _isInitialized = false
    }
}

// MARK: - LSP Data Type Tests

@Suite("LSP Data Types")
struct LSPDataTypeTests {

    @Test("LSPTypeInfo stores type and documentation")
    func typeInfoBasic() {
        let info = LSPTypeInfo(type: "String", documentation: "A Unicode string value")
        #expect(info.type == "String")
        #expect(info.documentation == "A Unicode string value")
    }

    @Test("LSPTypeInfo without documentation")
    func typeInfoNoDoc() {
        let info = LSPTypeInfo(type: "Int")
        #expect(info.type == "Int")
        #expect(info.documentation == nil)
    }

    @Test("LSPTypeInfo is Equatable")
    func typeInfoEquatable() {
        let a = LSPTypeInfo(type: "String", documentation: "doc")
        let b = LSPTypeInfo(type: "String", documentation: "doc")
        let c = LSPTypeInfo(type: "Int")
        #expect(a == b)
        #expect(a != c)
    }

    @Test("LSPTypeInfo is Codable")
    func typeInfoCodable() throws {
        let info = LSPTypeInfo(type: "UUID", documentation: "A universally unique identifier")
        let data = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(LSPTypeInfo.self, from: data)
        #expect(decoded == info)
    }

    @Test("LSPLocation stores file, line, column")
    func locationBasic() {
        let loc = LSPLocation(file: "Sources/Core/User.swift", line: 42, column: 10)
        #expect(loc.file == "Sources/Core/User.swift")
        #expect(loc.line == 42)
        #expect(loc.column == 10)
    }

    @Test("LSPLocation clamps line and column to minimum 1")
    func locationClampsToMin() {
        let loc = LSPLocation(file: "test.swift", line: 0, column: -5)
        #expect(loc.line == 1)
        #expect(loc.column == 1)
    }

    @Test("LSPLocation is Equatable")
    func locationEquatable() {
        let a = LSPLocation(file: "a.swift", line: 10, column: 5)
        let b = LSPLocation(file: "a.swift", line: 10, column: 5)
        let c = LSPLocation(file: "b.swift", line: 10, column: 5)
        #expect(a == b)
        #expect(a != c)
    }

    @Test("LSPLocation is Codable")
    func locationCodable() throws {
        let loc = LSPLocation(file: "Sources/Model.swift", line: 15, column: 3)
        let data = try JSONEncoder().encode(loc)
        let decoded = try JSONDecoder().decode(LSPLocation.self, from: data)
        #expect(decoded == loc)
    }
}

// MARK: - MockLSPClient Tests

@Suite("MockLSPClient protocol conformance")
struct MockLSPClientTests {

    @Test("mock starts uninitialized")
    func startsUninitialized() async {
        let client = MockLSPClient()
        let initialized = await client.isInitialized
        #expect(!initialized)
    }

    @Test("initialize sets initialized state")
    func initializeSetsState() async throws {
        let client = MockLSPClient()
        try await client.initialize(projectRoot: "/tmp/project")
        let initialized = await client.isInitialized
        #expect(initialized)
        #expect(client.initializeCallCount == 1)
    }

    @Test("initialize is idempotent after first call")
    func initializeIdempotent() async throws {
        let client = MockLSPClient()
        try await client.initialize(projectRoot: "/tmp/project")
        try await client.initialize(projectRoot: "/tmp/project")
        #expect(client.initializeCallCount == 2)
    }

    @Test("diagnostics throws when not initialized")
    func diagnosticsThrowsNotInitialized() async {
        let client = MockLSPClient()
        await #expect(throws: LSPClientError.self) {
            _ = try await client.diagnostics(file: "/tmp/test.swift")
        }
    }

    @Test("diagnostics returns injected values")
    func diagnosticsReturnsInjected() async throws {
        let expectedDiag = MetsukeDiagnostic(
            file: "test.swift",
            line: 10,
            column: 5,
            message: "cannot find type 'Foo'",
            severity: .error
        )
        let client = MockLSPClient(diagnostics: ["/tmp/test.swift": [expectedDiag]])
        try await client.initialize(projectRoot: "/tmp")

        let diags = try await client.diagnostics(file: "/tmp/test.swift")
        #expect(diags.count == 1)
        #expect(diags[0] == expectedDiag)
    }

    @Test("diagnostics returns empty for unknown file")
    func diagnosticsEmptyForUnknown() async throws {
        let client = MockLSPClient()
        try await client.initialize(projectRoot: "/tmp")

        let diags = try await client.diagnostics(file: "/tmp/unknown.swift")
        #expect(diags.isEmpty)
    }

    @Test("hover returns injected result")
    func hoverReturnsInjected() async throws {
        let info = LSPTypeInfo(type: "String", documentation: "A string")
        let client = MockLSPClient(hoverResult: info)
        try await client.initialize(projectRoot: "/tmp")

        let result = try await client.hover(file: "/tmp/test.swift", line: 1, col: 1)
        #expect(result == info)
    }

    @Test("hover returns nil when no result configured")
    func hoverReturnsNil() async throws {
        let client = MockLSPClient()
        try await client.initialize(projectRoot: "/tmp")

        let result = try await client.hover(file: "/tmp/test.swift", line: 1, col: 1)
        #expect(result == nil)
    }

    @Test("definition returns injected result")
    func definitionReturnsInjected() async throws {
        let loc = LSPLocation(file: "Core/User.swift", line: 5, column: 1)
        let client = MockLSPClient(definitionResult: loc)
        try await client.initialize(projectRoot: "/tmp")

        let result = try await client.definition(symbol: "User")
        #expect(result == loc)
    }

    @Test("references returns injected results")
    func referencesReturnsInjected() async throws {
        let refs = [
            LSPLocation(file: "a.swift", line: 10, column: 5),
            LSPLocation(file: "b.swift", line: 20, column: 3),
        ]
        let client = MockLSPClient(referencesResult: refs)
        try await client.initialize(projectRoot: "/tmp")

        let result = try await client.references(symbol: "User")
        #expect(result.count == 2)
        #expect(result == refs)
    }

    @Test("shutdown resets initialized state")
    func shutdownResetsState() async throws {
        let client = MockLSPClient()
        try await client.initialize(projectRoot: "/tmp")
        await client.shutdown()

        let initialized = await client.isInitialized
        #expect(!initialized)
        #expect(client.shutdownCallCount == 1)
    }

    @Test("initialize throws when configured to fail")
    func initializeThrowsOnFailure() async {
        let client = MockLSPClient(shouldThrowOnInit: true)
        await #expect(throws: LSPClientError.self) {
            try await client.initialize(projectRoot: "/tmp")
        }
    }
}

// MARK: - LSPClientError Tests

@Suite("LSPClientError")
struct LSPClientErrorTests {

    @Test("error cases are equatable")
    func errorsEquatable() {
        #expect(LSPClientError.notInitialized == LSPClientError.notInitialized)
        #expect(LSPClientError.timeout == LSPClientError.timeout)
        #expect(LSPClientError.sandboxViolation("a") == LSPClientError.sandboxViolation("a"))
        #expect(LSPClientError.sandboxViolation("a") != LSPClientError.sandboxViolation("b"))
        #expect(LSPClientError.notInitialized != LSPClientError.timeout)
    }

    @Test("processStartFailed carries message")
    func processStartFailedMessage() {
        let err = LSPClientError.processStartFailed("exec not found")
        if case .processStartFailed(let msg) = err {
            #expect(msg == "exec not found")
        } else {
            Issue.record("Expected processStartFailed")
        }
    }

    @Test("rpcError carries message")
    func rpcErrorMessage() {
        let err = LSPClientError.rpcError("invalid json")
        if case .rpcError(let msg) = err {
            #expect(msg == "invalid json")
        } else {
            Issue.record("Expected rpcError")
        }
    }

    @Test("fileOutsideSandbox carries path")
    func fileOutsideSandboxPath() {
        let err = LSPClientError.fileOutsideSandbox("/etc/passwd")
        if case .fileOutsideSandbox(let path) = err {
            #expect(path == "/etc/passwd")
        } else {
            Issue.record("Expected fileOutsideSandbox")
        }
    }
}
