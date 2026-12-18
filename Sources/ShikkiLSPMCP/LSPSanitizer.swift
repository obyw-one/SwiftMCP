import Foundation

// MARK: - LSPSanitizer
//
// BR-SCIP-WIRING: BudgetTelemetry wired here per features/shikki-nats-domain-publishers-2026-05-17.md §W3.
// When output is truncated, the async `sanitize(_:runID:telemetry:)` overload emits
// `budget.output_truncated.lsp-sanitizer` to NATS via BudgetTelemetry.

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

    public init() {}

    /// Sanitize a raw LSP output string for safe agent prompt injection.
    ///
    /// - Parameter raw: Raw output from sourcekit-lsp.
    /// - Returns: Sanitized string, or a rejection message if injection detected.
    public func sanitize(_ raw: String) -> String {
        // 1. Strip ANSI escape sequences
        var result = stripANSI(raw)

        // 2. Strip control characters except \n and \t
        result = stripControlChars(result)

        // 3. Check for prompt injection patterns
        if containsInjection(result) {
            return "\(Self.diagnosticPrefix) [REJECTED: suspicious content filtered]"
        }

        // 4. Truncate
        if result.count > Self.maxOutputLength {
            let truncated = String(result.prefix(Self.maxOutputLength))
            result = truncated + "... [truncated]"
        }

        // 5. Trim
        result = result.trimmingCharacters(in: .whitespaces)

        return result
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

    // MARK: - BudgetTelemetry wiring (BR-SCIP-WIRING / BR-TJ-06)

    /// Sanitize with optional telemetry emission on truncation.
    ///
    /// When the sanitized result is truncated, emits a
    /// `budget.output_truncated.lsp-sanitizer` event via `BudgetTelemetry`.
    ///
    /// - Parameters:
    ///   - raw:      Raw LSP output string.
    ///   - runID:    Caller-supplied run identifier for telemetry correlation.
    ///   - telemetry: `BudgetTelemetry` actor to notify on truncation. Nil = no-op.
    /// - Returns: Sanitized string (same as `sanitize(_:)`).
    @discardableResult
    public func sanitize(
        _ raw: String,
        runID: String,
        telemetry: BudgetTelemetry?
    ) async -> String {
        let result = sanitize(raw)

        // Emit telemetry when truncation actually fired
        if let telemetry, raw.count > Self.maxOutputLength {
            let dropped = raw.count - Self.maxOutputLength
            await telemetry.emit(
                runID: runID,
                scope: "lsp-sanitizer",
                tokensConsumed: raw.count,
                tokensBudget: Self.maxOutputLength,
                tokensDropped: dropped,
                droppedSections: ["lsp-tail"]
            )
        }

        return result
    }
}
