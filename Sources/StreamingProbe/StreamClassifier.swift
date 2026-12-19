#if os(macOS) || os(Linux)
import Foundation
import ShellKitTerminal

// MARK: - ProbeTimeline

/// The one origin both sides of a measurement count from.
///
/// The server records when it flushed an event and a client records when that event arrived;
/// the two numbers are only comparable against a shared, monotonic origin, so the server and
/// every candidate client are handed the same `ProbeTimeline` for a run.
public struct ProbeTimeline: Sendable {
    /// The instant the run started. Monotonic: a clock change during a run cannot move it.
    public let origin: ContinuousClock.Instant

    public init(origin: ContinuousClock.Instant = ContinuousClock.now) {
        self.origin = origin
    }

    /// How long after the origin `instant` is.
    public func elapsed(at instant: ContinuousClock.Instant = ContinuousClock.now) -> Duration {
        origin.duration(to: instant)
    }
}

// MARK: - ProbeCandidate

/// The HTTP/SSE clients question S4 weighs: which of them hands bytes to its caller as they
/// arrive, rather than when the response is complete. The roster is closed — `StreamProbeReport`
/// refuses to render while any member of it is unmeasured.
public enum ProbeCandidate: String, Sendable, CaseIterable, Equatable {
    /// Foundation's `URLSession` read through `URLSessionDataDelegate.didReceive`, which is the
    /// only streaming surface swift-corelibs-foundation offers on Linux (`bytes(for:)` is Darwin only).
    case foundationURLSessionDelegate
    /// swift-server/async-http-client, consumed through its `HTTPClientResponse.Body` sequence.
    case asyncHTTPClient
    /// A bare SwiftNIO `NIOHTTP1` client pipeline, which is the floor every other candidate is measured against.
    case nioHTTP1

    /// Every candidate, in report order.
    public static let roster: [ProbeCandidate] = allCases

    /// The name the report prints.
    public var label: String {
        switch self {
        case .foundationURLSessionDelegate: "Foundation URLSession (delegate)"
        case .asyncHTTPClient: "AsyncHTTPClient"
        case .nioHTTP1: "SwiftNIO NIOHTTP1"
        }
    }
}

// MARK: - Samples and verdicts

/// One event arriving at a client: its index, and how long after the run's origin it was read.
public struct StreamSample: Sendable, Equatable {
    public let index: Int
    public let receivedAfter: Duration

    public init(index: Int, receivedAfter: Duration) {
        self.index = index
        self.receivedAfter = receivedAfter
    }
}

/// What a client did with a response the server sent in pieces.
public enum StreamVerdict: String, Sendable, Equatable {
    /// The first event reached the caller before the server had sent the last one.
    case streamed
    /// Nothing reached the caller until the server had finished sending.
    case buffered
}

/// One candidate's measured result against one probe run.
public struct StreamMeasurement: Sendable, Equatable {
    public let candidate: ProbeCandidate
    public let verdict: StreamVerdict
    /// How many events the server sent, which is also how many the client had to read for the
    /// measurement to count.
    public let eventCount: Int
    /// When the client saw its first event.
    public let firstArrival: Duration
    /// When the server flushed its last event.
    public let lastSend: Duration
    /// `lastSend - firstArrival`: positive while the server was still sending when the client
    /// got its first event, which is the definition of streamed.
    public let margin: Duration
}

/// Why a measurement could not be made. A failed measurement is never a verdict: a client that
/// read nothing is not a client that buffered.
public enum StreamClassifierError: Error, Equatable {
    case noEventEmitted(ProbeCandidate)
    case noEventReceived(ProbeCandidate)
    case incompleteStream(ProbeCandidate, received: Int, emitted: Int)
}

// MARK: - StreamClassifier

/// Turns one run's send times and arrival times into a verdict.
public enum StreamClassifier {
    /// Compares the client's first arrival with the server's last send.
    ///
    /// Streaming is decided by overlap, not by throughput: if the first event was already in the
    /// caller's hands while the server still had events to send, no layer between them held the
    /// response back. A client that read every event but only after the last send buffered it.
    public static func classify(
        candidate: ProbeCandidate,
        emissions: [ProbeEmission],
        arrivals: [StreamSample]
    ) throws -> StreamMeasurement {
        guard let lastSend = emissions.map(\.sentAfter).max() else {
            throw StreamClassifierError.noEventEmitted(candidate)
        }
        guard let firstArrival = arrivals.map(\.receivedAfter).min() else {
            throw StreamClassifierError.noEventReceived(candidate)
        }
        guard arrivals.count == emissions.count else {
            throw StreamClassifierError.incompleteStream(candidate, received: arrivals.count, emitted: emissions.count)
        }
        return StreamMeasurement(
            candidate: candidate,
            verdict: firstArrival < lastSend ? .streamed : .buffered,
            eventCount: emissions.count,
            firstArrival: firstArrival,
            lastSend: lastSend,
            margin: lastSend - firstArrival)
    }
}

// MARK: - Report

/// Why a report could not be rendered.
public enum StreamProbeReportError: Error, Equatable {
    /// The roster holds a candidate the run produced no measurement for. The probe reports this
    /// instead of printing a table that quietly omits it.
    case candidatesUnmeasured([ProbeCandidate])
}

/// The answer to S4 for one host: every candidate of the roster with its measured verdict.
public struct StreamProbeReport: Sendable, Equatable {
    /// The host the run was made on, which is half the answer — the same client can stream on one
    /// platform and buffer on another.
    public let platform: String
    /// The spacing the server was configured with.
    public let eventSpacing: Duration
    /// One measurement per roster member, in roster order.
    public let measurements: [StreamMeasurement]

    /// Builds the report, or refuses because the roster is not covered.
    public static func build(
        roster: [ProbeCandidate] = ProbeCandidate.roster,
        measurements: [StreamMeasurement],
        platform: String = ProbeHostPlatform.name,
        eventSpacing: Duration
    ) throws -> StreamProbeReport {
        let measured = Set(measurements.map(\.candidate))
        let missing = roster.filter { !measured.contains($0) }
        guard missing.isEmpty else { throw StreamProbeReportError.candidatesUnmeasured(missing) }
        let ordered = roster.compactMap { candidate in measurements.first { $0.candidate == candidate } }
        return StreamProbeReport(platform: platform, eventSpacing: eventSpacing, measurements: ordered)
    }

    /// The markdown table the measurement is recorded as.
    public var renderedTable: String {
        // WHY: ShellKit owns table rendering and escapes every cell; a hand-built row cannot escape a pipe in a label.
        let table = MarkdownTable(
            columns: [
                .init("candidate"),
                .init("verdict"),
                .init("first arrival", alignment: .trailing),
                .init("last send", alignment: .trailing),
                .init("margin", alignment: .trailing),
                .init("events", alignment: .trailing),
            ],
            caption: "\(platform), events \(eventSpacing.probeMilliseconds) ms apart")
        let rows = measurements.map { measurement in
            [
                measurement.candidate.label,
                measurement.verdict.rawValue,
                "\(measurement.firstArrival.probeMilliseconds) ms",
                "\(measurement.lastSend.probeMilliseconds) ms",
                "\(measurement.margin.probeMilliseconds) ms",
                "\(measurement.eventCount)",
            ]
        }
        return table.rendered(rows: rows)
    }
}

// MARK: - ProbeHostPlatform

/// The platform name a report carries.
public enum ProbeHostPlatform {
    public static let name: String = {
        #if os(macOS)
        return "macOS"
        #elseif os(Linux)
        return "Linux"
        #else
        return "unknown"
        #endif
    }()
}

extension Duration {
    /// Milliseconds, rounded to one decimal — the resolution a 200 ms probe is read at.
    var probeMilliseconds: Double {
        let components = self.components
        let milliseconds = Double(components.seconds) * 1000 + Double(components.attoseconds) / 1_000_000_000_000_000
        return (milliseconds * 10).rounded() / 10
    }
}
#endif
