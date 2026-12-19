import CoreKitTestSupport
import Foundation
import Testing
@testable import StreamingProbe

@Suite("StreamingProbe — the harness that answers which client streams")
struct StreamingProbeTests {
    private static let spacing = Duration.milliseconds(150)
    private static let eventCount = 6

    // MARK: - T-S1

    @Test("T-S1 the probe server emits its events at the configured spacing, not in one burst")
    func probeServerEmitsAtTheConfiguredSpacing() async throws {
        let configuration = ProbeServerConfiguration(eventCount: Self.eventCount, spacing: Self.spacing)
        let server = ProbeServer(configuration: configuration)
        let url = try await server.start()
        let arrivals = try await NIOHTTP1ProbeClient().stream(from: url, timeline: server.timeline)
        try await server.stop()

        let emissions = server.emissions
        #expect(emissions.map(\.index) == Array(0..<Self.eventCount))
        #expect(arrivals.map(\.index) == Array(0..<Self.eventCount))

        let gaps = zip(emissions.dropFirst(), emissions).map { later, earlier in later.sentAfter - earlier.sentAfter }
        #expect(gaps.count == Self.eventCount - 1)
        #expect(gaps.allSatisfy { $0 >= Self.spacing / 2 }, "events arrived closer together than the spacing: \(gaps)")

        let first = try #require(emissions.first).sentAfter
        let last = try #require(emissions.last).sentAfter
        let span = last - first
        let expected = Self.spacing * (Self.eventCount - 1)
        #expect(span >= expected / 2)
        #expect(span <= expected * 6, "the schedule drifted far past the configured spacing: \(span)")
    }

    // MARK: - T-S2

    @Test("T-S2 the classifier calls a streaming stub streamed and a buffering stub buffered")
    func classifierSeparatesStreamingFromBuffering() throws {
        let emissions = (0..<4).map { ProbeEmission(index: $0, sentAfter: .milliseconds(200 * $0)) }

        let streaming = try StreamClassifier.classify(
            candidate: .nioHTTP1,
            emissions: emissions,
            arrivals: (0..<4).map { StreamSample(index: $0, receivedAfter: .milliseconds(200 * $0 + 5)) })
        #expect(streaming.verdict == .streamed)
        #expect(streaming.margin > .zero)
        #expect(streaming.eventCount == 4)

        let buffering = try StreamClassifier.classify(
            candidate: .foundationURLSessionDelegate,
            emissions: emissions,
            arrivals: (0..<4).map { StreamSample(index: $0, receivedAfter: .milliseconds(650)) })
        #expect(buffering.verdict == .buffered)
        #expect(buffering.margin < .zero)

        #expect(throws: StreamClassifierError.noEventReceived(.asyncHTTPClient)) {
            try StreamClassifier.classify(candidate: .asyncHTTPClient, emissions: emissions, arrivals: [])
        }
        #expect(throws: StreamClassifierError.incompleteStream(.asyncHTTPClient, received: 1, emitted: 4)) {
            try StreamClassifier.classify(
                candidate: .asyncHTTPClient,
                emissions: emissions,
                arrivals: [StreamSample(index: 0, receivedAfter: .milliseconds(1))])
        }
    }

    // MARK: - T-S3

    @Test("T-S3 the report names every candidate with a verdict, and refuses to render while one is unmeasured")
    func reportCoversTheWholeRoster() throws {
        let measurements = ProbeCandidate.roster.map { candidate in
            StreamMeasurement(
                candidate: candidate,
                verdict: .streamed,
                eventCount: 4,
                firstArrival: .milliseconds(5),
                lastSend: .milliseconds(600),
                margin: .milliseconds(595))
        }

        let report = try StreamProbeReport.build(measurements: measurements, platform: "macOS", eventSpacing: .milliseconds(200))
        #expect(report.measurements.map(\.candidate) == ProbeCandidate.roster)
        for candidate in ProbeCandidate.roster {
            #expect(report.renderedTable.contains(candidate.label))
        }
        #expect(!report.renderedTable.contains("unmeasured"))

        let withoutAHC = measurements.filter { $0.candidate != .asyncHTTPClient }
        #expect(throws: StreamProbeReportError.candidatesUnmeasured([.asyncHTTPClient])) {
            try StreamProbeReport.build(measurements: withoutAHC, platform: "macOS", eventSpacing: .milliseconds(200))
        }
    }

    // MARK: - T-S4

    @Test("T-S4 the probe carries nothing that cannot build on Linux, and the Linux job builds it")
    func probeIsBuildableOnLinux() throws {
        let sources = try Self.probeSources()
        #expect(!sources.isEmpty, "the scan found no probe sources, so it proves nothing")

        let appleOnly = ["AppKit", "UIKit", "Darwin", "CoreFoundation", "Network", "Security", "OSLog", "Combine", "SwiftUI"]
        for source in sources {
            for module in appleOnly {
                #expect(!source.text.contains("import \(module)"), "\(source.name) imports \(module), which Linux has not")
            }
            if source.text.contains("import FoundationNetworking") {
                #expect(
                    source.text.contains("#if canImport(FoundationNetworking)"),
                    "\(source.name) imports FoundationNetworking unguarded, which macOS has not")
            }
        }

        let pipeline = try String(contentsOf: Self.linuxPipeline, encoding: .utf8)
        #expect(pipeline.contains("swift:6.3-jammy"), "the Linux job must name the container the probe was measured in")
        #expect(pipeline.contains("swift build --target StreamingProbe"), "the Linux job must build the probe")
        #expect(pipeline.contains("StreamingProbeCLI"), "the Linux job must run the probe and print its table")
        #expect(pipeline.contains("pull_request"), "BR-T0-11: the platform pipeline runs on pull-request events")
        #expect(pipeline.contains("platform: linux/amd64"), "the Linux job must ask for a Linux agent")
    }

    // MARK: - Fixtures

    private static let linuxPipeline = TestPackagePaths.packageRoot().appending(components: ".woodpecker", "build-linux.yml")

    private static func probeSources() throws -> [(name: String, text: String)] {
        let modules = ["StreamingProbe", "StreamingProbeCLI"].map { TestPackagePaths.sourcesRoot(ofModule: $0) }
        var sources: [(name: String, text: String)] = []
        for module in modules {
            let enumerator = FileManager.default.enumerator(at: module, includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                sources.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
            }
        }
        return sources
    }
}
