#if os(macOS) || os(Linux)
import Foundation

/// Why a run could not measure a candidate.
public struct ProbeRunFailure: Error, Sendable, Equatable {
    public let candidate: ProbeCandidate
    /// The error as reported, never rewritten into a guess at its cause.
    public let reason: String
}

/// One measurement of one candidate against a freshly started server.
public enum ProbeRun {
    /// Every candidate of the roster, each with the runner that answers for it.
    public static var clients: [any ProbeClientRunning] {
        [FoundationURLSessionProbeClient(), AsyncHTTPClientProbeClient(), NIOHTTP1ProbeClient()]
    }

    /// Starts a server, reads it with `client`, and classifies the two halves against each other.
    ///
    /// Each candidate gets its own server and its own timeline: a run measures a client against a
    /// stream nothing else is reading.
    public static func measure(
        _ client: any ProbeClientRunning,
        configuration: ProbeServerConfiguration = ProbeServerConfiguration()
    ) async throws -> StreamMeasurement {
        let server = ProbeServer(configuration: configuration)
        let url = try await server.start()
        do {
            let arrivals = try await client.stream(from: url, timeline: server.timeline)
            try await server.stop()
            return try StreamClassifier.classify(candidate: client.candidate, emissions: server.emissions, arrivals: arrivals)
        } catch {
            try? await server.stop()
            throw error
        }
    }

    /// Measures every candidate and reports both what was measured and what failed. A failure is
    /// returned, not swallowed: `StreamProbeReport.build` then refuses the incomplete roster.
    public static func measureRoster(
        configuration: ProbeServerConfiguration = ProbeServerConfiguration()
    ) async -> (measurements: [StreamMeasurement], failures: [ProbeRunFailure]) {
        var measurements: [StreamMeasurement] = []
        var failures: [ProbeRunFailure] = []
        for client in clients {
            do {
                measurements.append(try await measure(client, configuration: configuration))
            } catch {
                failures.append(ProbeRunFailure(candidate: client.candidate, reason: "\(error)"))
            }
        }
        return (measurements, failures)
    }
}
#endif
