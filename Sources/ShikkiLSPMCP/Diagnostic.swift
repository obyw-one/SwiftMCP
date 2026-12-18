import Foundation

/// Severity level for a Metsuke compiler diagnostic.
public enum MetsukeSeverity: String, Sendable, Codable, Comparable {
    case error
    case warning
    case note

    // MARK: - Comparable

    private var sortOrder: Int {
        switch self {
        case .error: return 0
        case .warning: return 1
        case .note: return 2
        }
    }

    public static func < (lhs: MetsukeSeverity, rhs: MetsukeSeverity) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }
}

/// A single compiler diagnostic parsed from structured compiler output.
///
/// All string fields are sanitized to prevent prompt injection:
/// - Control characters stripped
/// - Length capped at ``MetsukeDiagnostic/maxMessageLength``
/// - No ANSI escape codes
public struct MetsukeDiagnostic: Sendable, Codable, Equatable, Hashable {

    /// Maximum allowed length for the message field (security: prevent prompt injection).
    public static let maxMessageLength = 500

    /// Source file path (relative to project root).
    public let file: String
    /// 1-based line number.
    public let line: Int
    /// 1-based column number.
    public let column: Int
    /// Sanitized diagnostic message.
    public let message: String
    /// Severity level.
    public let severity: MetsukeSeverity

    public init(
        file: String,
        line: Int,
        column: Int,
        message: String,
        severity: MetsukeSeverity
    ) {
        self.file = MetsukeDiagnostic.sanitize(file)
        self.line = max(1, line)
        self.column = max(1, column)
        self.message = MetsukeDiagnostic.sanitize(
            String(message.prefix(MetsukeDiagnostic.maxMessageLength))
        )
        self.severity = severity
    }

    // MARK: - Sanitization (Security)

    /// Sanitize a string to prevent prompt injection and control character abuse.
    ///
    /// Strips:
    /// - ANSI escape sequences (e.g. `\e[31m`)
    /// - Control characters (except newline and tab)
    /// - Leading/trailing whitespace
    static func sanitize(_ input: String) -> String {
        // Strip ANSI escape sequences
        var result = input
        // Pattern: ESC[ ... m  or ESC[ ... other terminal codes
        let ansiPattern = #"\x1B\[[0-9;]*[A-Za-z]"#
        if let regex = try? NSRegularExpression(pattern: ansiPattern) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }

        // Strip control characters except \n and \t
        result = String(result.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || !scalar.properties.isDefaultIgnorableCodePoint && scalar.value >= 0x20
        })

        return result.trimmingCharacters(in: .whitespaces)
    }
}

/// A suggested fix based on TypeMap data when a "cannot find type" error is detected.
public struct MetsukeTypeSuggestion: Sendable, Codable, Equatable {
    /// The unknown type name from the diagnostic.
    public let unknownType: String
    /// Suggested fully qualified type (e.g. "BrainyCore.MediaItem").
    public let suggestedType: String
    /// The module that contains the suggested type.
    public let module: String

    public init(unknownType: String, suggestedType: String, module: String) {
        self.unknownType = unknownType
        self.suggestedType = suggestedType
        self.module = module
    }
}

/// The result of a compilation feedback check.
public struct CompilationResult: Sendable {
    /// All diagnostics found.
    public let diagnostics: [MetsukeDiagnostic]
    /// Type-based suggestions derived from TypeMap.
    public let suggestions: [MetsukeTypeSuggestion]
    /// Which escalation level resolved the issue (0 = no errors, 1-4 = escalation levels).
    public let escalationLevel: Int

    public init(
        diagnostics: [MetsukeDiagnostic],
        suggestions: [MetsukeTypeSuggestion] = [],
        escalationLevel: Int = 0
    ) {
        self.diagnostics = diagnostics
        self.suggestions = suggestions
        self.escalationLevel = escalationLevel
    }

    /// Whether compilation succeeded with no errors.
    public var isSuccess: Bool {
        !diagnostics.contains { $0.severity == .error }
    }

    /// Only the error-level diagnostics.
    public var errors: [MetsukeDiagnostic] {
        diagnostics.filter { $0.severity == .error }
    }

    /// Only the warning-level diagnostics.
    public var warnings: [MetsukeDiagnostic] {
        diagnostics.filter { $0.severity == .warning }
    }
}
