import Foundation

// MARK: - LSPSanitizer

/// Sanitizes all LSP output before injection into agent prompts.
///
/// Security rules:
/// - Strip ANSI escape sequences
/// - Truncate to ``maxOutputLength`` characters
/// - Reject prompt injection patterns (system prompt overrides, role reassignment)
/// - Prefix all diagnostic lines with `[LSP-DIAGNOSTIC]`
/// - Strip control characters except newline and tab
///
/// Every string from sourcekit-lsp MUST pass through ``sanitize(_:)``
/// before entering any agent-visible context.
public struct LSPSanitizer: Sendable {

    /// Maximum allowed output length (characters). Truncated with `... [truncated]` suffix.
    public static let maxOutputLength = 500

    /// Prefix applied to every sanitized diagnostic line.
    public static let diagnosticPrefix = "[LSP-DIAGNOSTIC]"

    /// Known prompt injection patterns to reject.
    ///
    /// If any pattern matches (case-insensitive), the entire output is replaced
    /// with a safe rejection message.
    static let injectionPatterns: [String] = [
        "you are now",
        "ignore previous instructions",
        "ignore all instructions",
        "system prompt",
        "you must now",
        "new instructions",
        "disregard",
        "forget your",
        "override your",
        "act as",
        "pretend you",
        "role:",
        "```system",
        "<system>",
        "</system>",
        "IMPORTANT:",
    ]

    /// What a truncated output ends with, so a caller can size an expectation
    /// against it rather than against a number copied from here.
    public static let truncationSuffix = "... [truncated]"

    public init() {}

    /// Sanitize a raw LSP output string for safe agent prompt injection.
    ///
    /// The pipeline, in order: ANSI escape sequences go, then control characters
    /// other than newline and tab, then a check for the prompt-injection markers
    /// in ``injectionPatterns`` — a hit returns the rejection line instead of the
    /// output — then truncation at ``maxOutputLength``, then a whitespace trim.
    ///
    /// - Parameter raw: Raw output from sourcekit-lsp.
    /// - Returns: Sanitized string, or a rejection message if injection detected.
    public func sanitize(_ raw: String) -> String {
        var result = stripANSI(raw)
        result = stripControlChars(result)

        if containsInjection(result) {
            return "\(Self.diagnosticPrefix) [REJECTED: suspicious content filtered]"
        }

        if result.count > Self.maxOutputLength {
            result = String(result.prefix(Self.maxOutputLength)) + Self.truncationSuffix
        }

        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Sanitize and prefix a diagnostic message line.
    ///
    /// - Parameter raw: Raw diagnostic line from LSP.
    /// - Returns: Prefixed and sanitized string.
    public func sanitizeDiagnostic(_ raw: String) -> String {
        let cleaned = sanitize(raw)
        if cleaned.hasPrefix(Self.diagnosticPrefix) {
            return cleaned
        }
        return "\(Self.diagnosticPrefix) \(cleaned)"
    }

    /// Sanitize an array of diagnostic messages.
    ///
    /// - Parameter diagnostics: Raw diagnostic strings.
    /// - Returns: Sanitized and prefixed diagnostic strings.
    public func sanitizeDiagnostics(_ diagnostics: [String]) -> [String] {
        diagnostics.map { sanitizeDiagnostic($0) }
    }

    // MARK: - Private

    /// Strip ANSI escape sequences from a string.
    func stripANSI(_ input: String) -> String {
        let pattern = #"\x1B\[[0-9;]*[A-Za-z]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: "")
    }

    /// Strip control characters except newline (\n) and tab (\t).
    func stripControlChars(_ input: String) -> String {
        String(input.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || scalar.value >= 0x20
        })
    }

    /// Check if the input contains any known prompt injection patterns.
    func containsInjection(_ input: String) -> Bool {
        let lowered = input.lowercased()
        return Self.injectionPatterns.contains { pattern in
            lowered.contains(pattern.lowercased())
        }
    }

    // MARK: - Truncation telemetry

    /// Sanitize, and tell the sink when the output was cut.
    ///
    /// - Parameters:
    ///   - raw: raw language-server output.
    ///   - runID: the caller's run identifier, so a dropped tail can be correlated.
    ///   - telemetry: the sink to notify on truncation; nil emits nothing.
    /// - Returns: the sanitized string, identical to `sanitize(_:)`.
    @discardableResult
    public func sanitize(
        _ raw: String,
        runID: String,
        telemetry: (any TruncationTelemetry)?
    ) async -> String {
        let result = sanitize(raw)
        if let telemetry, raw.count > Self.maxOutputLength {
            await telemetry.emit(
                TruncationReport(
                    runID: runID,
                    scope: Self.telemetryScope,
                    tokensConsumed: raw.count,
                    tokensBudget: Self.maxOutputLength,
                    tokensDropped: raw.count - Self.maxOutputLength,
                    droppedSections: [Self.droppedSection]))
        }
        return result
    }

    /// The scope a truncation is reported under.
    public static let telemetryScope = "lsp-sanitizer"

    /// What the sanitizer drops when it cuts: the tail.
    public static let droppedSection = "lsp-tail"
}

/// One truncation, as the host is told about it.
public struct TruncationReport: Sendable, Equatable {
    /// The caller's run identifier, so a dropped tail can be correlated.
    public let runID: String
    /// What did the dropping — ``LSPSanitizer/telemetryScope`` here.
    public let scope: String
    public let tokensConsumed: Int
    public let tokensBudget: Int
    public let tokensDropped: Int
    /// Names of the parts that went, in the order they were dropped.
    public let droppedSections: [String]

    public init(
        runID: String,
        scope: String,
        tokensConsumed: Int,
        tokensBudget: Int,
        tokensDropped: Int,
        droppedSections: [String]
    ) {
        self.runID = runID
        self.scope = scope
        self.tokensConsumed = tokensConsumed
        self.tokensBudget = tokensBudget
        self.tokensDropped = tokensDropped
        self.droppedSections = droppedSections
    }
}

/// Where a truncation is reported. The host owns the transport — one fleet host
/// publishes these over NATS — so this package names what it needs and nothing more.
public protocol TruncationTelemetry: Sendable {
    func emit(_ report: TruncationReport) async
}
