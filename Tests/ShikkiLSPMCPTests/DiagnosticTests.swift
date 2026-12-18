import CoreKit
import Foundation
import Testing
@testable import ShikkiLSPMCP

@Suite("MetsukeDiagnostic — Data Model")
struct DiagnosticTests {

    // MARK: - MetsukeDiagnostic Construction

    @Test("MetsukeDiagnostic stores all fields correctly")
    func diagnosticFields() {
        let diag = MetsukeDiagnostic(
            file: "Sources/Core/User.swift",
            line: 42,
            column: 10,
            message: "cannot find type 'Foo' in scope",
            severity: .error
        )

        #expect(diag.file == "Sources/Core/User.swift")
        #expect(diag.line == 42)
        #expect(diag.column == 10)
        #expect(diag.message == "cannot find type 'Foo' in scope")
        #expect(diag.severity == .error)
    }

    @Test("MetsukeDiagnostic clamps negative line/column to 1")
    func diagnosticClampNegative() {
        let diag = MetsukeDiagnostic(
            file: "test.swift",
            line: -5,
            column: 0,
            message: "test",
            severity: .warning
        )

        #expect(diag.line == 1)
        #expect(diag.column == 1)
    }

    @Test("MetsukeDiagnostic round-trip encode/decode")
    func diagnosticRoundTrip() throws {
        let diag = MetsukeDiagnostic(
            file: "Sources/Core/Model.swift",
            line: 10,
            column: 5,
            message: "unused variable 'x'",
            severity: .warning
        )

        let data = try TestPaths.codec.encode(diag)
        let decoded = try TestPaths.codec.decode(MetsukeDiagnostic.self, from: data)

        #expect(decoded == diag)
    }

    @Test("MetsukeDiagnostic equality by all fields")
    func diagnosticEquality() {
        let a = MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "err", severity: .error)
        let b = MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "err", severity: .error)
        let c = MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "diff", severity: .error)

        #expect(a == b)
        #expect(a != c)
    }

    @Test("MetsukeDiagnostic is hashable for Set usage")
    func diagnosticHashable() {
        let diag1 = MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "err", severity: .error)
        let diag2 = MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "err", severity: .error)
        let diag3 = MetsukeDiagnostic(file: "b.swift", line: 2, column: 1, message: "err", severity: .error)

        var set: Set<MetsukeDiagnostic> = []
        set.insert(diag1)
        set.insert(diag2) // duplicate
        set.insert(diag3)

        #expect(set.count == 2)
    }

    // MARK: - Severity

    @Test("MetsukeSeverity raw values")
    func severityRawValues() {
        #expect(MetsukeSeverity.error.rawValue == "error")
        #expect(MetsukeSeverity.warning.rawValue == "warning")
        #expect(MetsukeSeverity.note.rawValue == "note")
    }

    @Test("MetsukeSeverity ordering: error < warning < note")
    func severityOrdering() {
        #expect(MetsukeSeverity.error < MetsukeSeverity.warning)
        #expect(MetsukeSeverity.warning < MetsukeSeverity.note)
        #expect(MetsukeSeverity.error < MetsukeSeverity.note)
    }

    // MARK: - Sanitization (Security)

    @Test("MetsukeDiagnostic sanitizes ANSI escape codes from message")
    func sanitizeANSI() {
        let diag = MetsukeDiagnostic(
            file: "test.swift",
            line: 1,
            column: 1,
            message: "\u{1B}[31merror:\u{1B}[0m cannot find type",
            severity: .error
        )

        #expect(!diag.message.contains("\u{1B}"))
        #expect(diag.message.contains("error:"))
        #expect(diag.message.contains("cannot find type"))
    }

    @Test("MetsukeDiagnostic sanitizes ANSI escape codes from file path")
    func sanitizeANSIInFile() {
        let diag = MetsukeDiagnostic(
            file: "\u{1B}[32mSources/Core/User.swift\u{1B}[0m",
            line: 1,
            column: 1,
            message: "test",
            severity: .error
        )

        #expect(!diag.file.contains("\u{1B}"))
        #expect(diag.file.contains("Sources/Core/User.swift"))
    }

    @Test("MetsukeDiagnostic truncates message at maxMessageLength")
    func truncateLongMessage() {
        let longMessage = String(repeating: "x", count: 1000)
        let diag = MetsukeDiagnostic(
            file: "test.swift",
            line: 1,
            column: 1,
            message: longMessage,
            severity: .error
        )

        #expect(diag.message.count <= MetsukeDiagnostic.maxMessageLength)
    }

    @Test("MetsukeDiagnostic strips control characters except newline and tab")
    func stripControlCharacters() {
        let message = "error:\u{00}hidden\u{07}text\ttab\nnewline"
        let sanitized = MetsukeDiagnostic.sanitize(message)

        #expect(!sanitized.contains("\u{00}"))
        #expect(!sanitized.contains("\u{07}"))
        #expect(sanitized.contains("\t"))
        #expect(sanitized.contains("\n"))
        #expect(sanitized.contains("error:"))
    }

    @Test("MetsukeDiagnostic trims whitespace")
    func trimWhitespace() {
        let sanitized = MetsukeDiagnostic.sanitize("  hello world  ")
        #expect(sanitized == "hello world")
    }

    // MARK: - MetsukeTypeSuggestion

    @Test("MetsukeTypeSuggestion stores fields correctly")
    func typeSuggestionFields() {
        let suggestion = MetsukeTypeSuggestion(
            unknownType: "MediaItem",
            suggestedType: "BrainyCore.MediaItem",
            module: "BrainyCore"
        )

        #expect(suggestion.unknownType == "MediaItem")
        #expect(suggestion.suggestedType == "BrainyCore.MediaItem")
        #expect(suggestion.module == "BrainyCore")
    }

    @Test("MetsukeTypeSuggestion round-trip encode/decode")
    func typeSuggestionRoundTrip() throws {
        let suggestion = MetsukeTypeSuggestion(
            unknownType: "Foo",
            suggestedType: "Core.Foo",
            module: "Core"
        )

        let data = try TestPaths.codec.encode(suggestion)
        let decoded = try TestPaths.codec.decode(MetsukeTypeSuggestion.self, from: data)

        #expect(decoded == suggestion)
    }

    // MARK: - CompilationResult

    @Test("CompilationResult isSuccess when no errors")
    func compilationResultSuccess() {
        let result = CompilationResult(diagnostics: [
            MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "unused", severity: .warning)
        ])

        #expect(result.isSuccess)
        #expect(result.errors.isEmpty)
        #expect(result.warnings.count == 1)
    }

    @Test("CompilationResult isSuccess false when errors present")
    func compilationResultFailure() {
        let result = CompilationResult(diagnostics: [
            MetsukeDiagnostic(file: "a.swift", line: 1, column: 1, message: "bad", severity: .error),
            MetsukeDiagnostic(file: "a.swift", line: 2, column: 1, message: "unused", severity: .warning),
        ])

        #expect(!result.isSuccess)
        #expect(result.errors.count == 1)
        #expect(result.warnings.count == 1)
    }

    @Test("CompilationResult empty diagnostics is success")
    func compilationResultEmpty() {
        let result = CompilationResult(diagnostics: [])

        #expect(result.isSuccess)
        #expect(result.errors.isEmpty)
        #expect(result.warnings.isEmpty)
    }
}
