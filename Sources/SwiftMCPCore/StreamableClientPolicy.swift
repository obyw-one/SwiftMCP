import Foundation

/// Why a Streamable HTTP client gave up. Each case is a different thing for the caller to do, which is why they
/// are not one `transportFailed` with a string inside.
public enum StreamableClientError: Error, Sendable, Equatable {
    /// The server can no longer replay from the last event this client saw: the gap is permanent, so the caller
    /// must start a fresh stream rather than keep waiting.
    case replayGapExceeded(lastSeen: Int)
    /// The reconnection budget ran out before the stream came back.
    case reconnectBudgetExhausted(attempts: Int)
    case refused(status: Int)
    case transportFailed(String)
}

/// Where the random part of a back-off delay comes from. Injected, so a test asserts the bounds of the schedule
/// rather than the behaviour of a random number generator.
public protocol JitterSource: Sendable {
    /// A fraction in 0...1.
    func fraction() -> Double
}

/// The source used when nobody injects one.
public struct SystemJitter: JitterSource {
    public init() {}
    public func fraction() -> Double { Double.random(in: 0...1) }
}

/// A fixed fraction, for tests and for a caller that wants no jitter at all.
public struct FixedJitter: JitterSource {
    public let value: Double
    public init(_ value: Double) { self.value = value }
    public func fraction() -> Double { value }
}

/// Exponential back-off with a ceiling and proportional jitter.
///
/// The ceiling is the number the replay window is sized against: a client that waits the longest this schedule
/// allows must still be replayable, which is what `ReplayLog.outlives(backoffCeiling:)` checks on the server.
public struct BackoffSchedule: Sendable {
    public let base: Duration
    public let ceiling: Duration
    public let maxAttempts: Int
    public let jitterFraction: Double
    private let jitter: any JitterSource

    public init(base: Duration = .milliseconds(200), ceiling: Duration = .seconds(30), maxAttempts: Int = 8, jitterFraction: Double = 0.25, jitter: any JitterSource = SystemJitter()) {
        self.base = base
        self.ceiling = ceiling
        self.maxAttempts = maxAttempts
        self.jitterFraction = jitterFraction
        self.jitter = jitter
    }

    /// The delay before attempt `attempt`, counting from 1. Doubling is computed in attoseconds and clamped at the
    /// ceiling BEFORE jitter, so no attempt can exceed `ceiling` whatever the jitter source returns.
    public func delay(forAttempt attempt: Int) -> Duration {
        guard attempt >= 1 else { return .zero }
        let exponent = min(attempt - 1, 32)
        let scaled = base * Int(truncating: NSDecimalNumber(decimal: pow(2, exponent)))
        let capped = scaled > ceiling ? ceiling : scaled
        let spread = jitterFraction * (jitter.fraction() * 2 - 1)
        let adjusted = capped * max(0, 1 + spread)
        return adjusted > ceiling ? ceiling : adjusted
    }

    /// Every delay this schedule can produce, which is what a caller sizes a replay window against.
    public var totalWorstCase: Duration {
        (1...maxAttempts).reduce(Duration.zero) { $0 + delay(forAttempt: $1) }
    }

    /// The same bound in seconds. The server's replay window is a `TimeInterval`, and the comparison between the
    /// two is the point of both numbers, so the conversion belongs here rather than at each call site.
    public var totalWorstCaseSeconds: TimeInterval {
        let parts = totalWorstCase.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

/// What to do when a stream drops: resume from the last event seen, or start over.
public enum ResumeDecision: Sendable, Equatable {
    case resume(from: Int)
    case startFresh
    case giveUp(StreamableClientError)
}

/// The resume rule, kept apart from both transports so the two clients cannot drift from each other.
public struct ResumePolicy: Sendable {
    public let schedule: BackoffSchedule

    public init(schedule: BackoffSchedule = BackoffSchedule()) { self.schedule = schedule }

    /// `serverCanReplay` is what the server answered for the id this client holds: a gap means the events are gone.
    public func decide(lastEventID: Int?, attempt: Int, serverCanReplay: Bool) -> ResumeDecision {
        guard attempt <= schedule.maxAttempts else {
            return .giveUp(.reconnectBudgetExhausted(attempts: attempt))
        }
        guard let lastEventID else { return .startFresh }
        guard serverCanReplay else { return .giveUp(.replayGapExceeded(lastSeen: lastEventID)) }
        return .resume(from: lastEventID)
    }
}
