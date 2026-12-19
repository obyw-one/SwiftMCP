#if os(macOS) || os(Linux)
import Foundation
import StreamingProbe

let configuration = ProbeServerConfiguration()
let outcome = await ProbeRun.measureRoster(configuration: configuration)

for failure in outcome.failures {
    FileHandle.standardError.write(Data("probe: \(failure.candidate.label) could not be measured: \(failure.reason)\n".utf8))
}

do {
    let report = try StreamProbeReport.build(measurements: outcome.measurements, eventSpacing: configuration.spacing)
    print(report.renderedTable)
    exit(outcome.failures.isEmpty ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("probe: no report — \(error)\n".utf8))
    exit(2)
}
#endif
