import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import ShikkiPluginAPI
import SwiftMCPCore
import Testing
@testable import SwiftMCPOutput

/// What the protocol fixes and what it leaves free, measured rather than argued.
///
/// The JSON-RPC envelope is not ours to choose: every MCP revision frames requests and responses as JSON-RPC 2.0,
/// so `StreamableHTTPHandler`'s answer is always JSON. What a tool returns INSIDE that envelope is free text, and
/// that is where `ToonOutput` already renders. These tests hold both halves of that boundary.
@Suite("tool result encoding")
struct ToolResultEncodingSizeTests {
    /// One encoding of the same document both ways, so the pair can be compared and printed.
    struct Measurement: Sendable, Equatable {
        let rows: Int
        let json: Int
        let toon: Int

        var ratio: Double { Double(toon) / Double(json) }
    }

    /// A tool result with the shape TOON is meant for: repeated rows sharing one set of keys.
    static func document(rowCount: Int) -> OutputDocument {
        let columns = [
            OutputColumn("scope"), OutputColumn("verdict"),
            OutputColumn("passed", alignment: .trailing), OutputColumn("duration_ms", alignment: .trailing),
        ]
        let rows = (0..<rowCount).map { index in
            OutputRow(["CoreKitSync\(index)", "green", "\(16 + index)", "\(2500 + index * 7)"])
        }
        return OutputDocument(sections: [
            OutputSection(title: "Gate runs", blocks: [.list(OutputList(columns: columns, rows: rows))])
        ])
    }

    @Test("T-TOON-1 the envelope stays JSON: a tool result is a JSON value whatever renders its content")
    func envelopeIsAlwaysJSON() throws {
        let result = AgentRenderer().toolResult(for: Self.document(rowCount: 3))
        let encoded = try JSONCodec().encode(result)
        let reparsed = try JSONCodec().decode(JSONValue.self, from: encoded)
        guard case .object = reparsed else {
            Issue.record("the tool result must decode as a JSON object, not as TOON text: \(reparsed)")
            return
        }
    }

    @Test("T-TOON-2 TOON is smaller than JSON on a repeated-row tool result, and the gap grows with rows")
    func toonIsSmallerOnRepeatedRows() throws {
        let renderer = AgentRenderer()
        var measured: [Measurement] = []
        for rowCount in [1, 10, 100] {
            let document = Self.document(rowCount: rowCount)
            let json = try JSONCodec().encode(renderer.structuredContent(for: document)).count
            let toon = try renderer.encode(renderer.toonValue(for: document)).utf8.count
            measured.append(Measurement(rows: rowCount, json: json, toon: toon))
        }
        for measurement in measured {
            #expect(measurement.toon < measurement.json,
                    "\(measurement.rows) rows: TOON \(measurement.toon) B vs JSON \(measurement.json) B")
        }
        // WHY: the saving must come from shared keys, so it has to widen with the row count, not stay flat.
        let first = try #require(measured.first)
        let last = try #require(measured.last)
        #expect(last.ratio < first.ratio,
                "measured: \(measured.map { "\($0.rows) rows TOON \($0.toon) B / JSON \($0.json) B" })")
    }
}
