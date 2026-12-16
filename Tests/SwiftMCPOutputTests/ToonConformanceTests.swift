import Foundation
import ShikkiPluginAPI
import SwiftMCPCore
import Testing
import ToonFormat

@testable import SwiftMCPOutput

// MARK: - The corpus itself

@Suite("TOON conformance — the package's own fixtures")
struct ToonPackageConformanceTests {

    /// Guards the suite below against a false green.
    ///
    /// `@Test(arguments:)` over an empty collection reports success, so a corpus that failed to load would
    /// make every conformance case vanish and the gate pass. This test is the floor that cannot vanish.
    @Test("the corpus loads from the resolved package, whole")
    func corpusLoads() throws {
        let cases = try ToonPackageFixtures.encode.get()
        #expect(cases.count == ToonPackageFixtures.expectedEncodeCaseCount)
        #expect(!cases.isEmpty)
    }

    /// Pins what the corpus was taken from, so a dependency bump that changes the specification release is
    /// read by a person instead of absorbed silently.
    @Test("the corpus is the pinned specification release")
    func corpusProvenance() throws {
        let provenance = try ToonPackageFixtures.provenance.get()
        #expect(provenance["repo"] == "toon-format/spec")
        #expect(provenance["source"] == "tests/fixtures")
        #expect(provenance["ref"]?.hasPrefix("v\(toonSpecVersion).") == true)
        #expect(provenance["sha"]?.count == 40)
    }

    /// T-PO-17 — every encode fixture of the package passes through the renderer and matches.
    ///
    /// The fixture goes through ``AgentRenderer/encode(_:encoding:)``, the renderer's own and only call into
    /// the TOON writer. Running `TOONEncoder` directly here would prove the dependency works and say nothing
    /// about what this package emits.
    @Test("T-PO-17 encode", arguments: ToonPackageFixtures.cases)
    func encodeFixture(_ fixture: ToonPackageFixture) throws {
        let renderer = AgentRenderer()
        let encoding = AgentRenderer.Encoding(
            delimiter: fixture.delimiter, indentSize: fixture.indentSize)

        guard !fixture.shouldError else {
            #expect(throws: (any Error).self) {
                try renderer.encode(fixture.input, encoding: encoding)
            }
            return
        }
        let expected = try #require(fixture.expected, "\(fixture.id) declares no expected text")
        #expect(try renderer.encode(fixture.input, encoding: encoding) == expected)
    }
}

// MARK: - The benchmark corpus

@Suite("TOON conformance — the W1 benchmark lists")
struct BenchmarkListEncodingTests {

    /// The four lists the spec's wave 1 measured: three real uniform lists and the non-uniform negative case.
    static let lists = ["plans", "backlog", "specs", "mixed"]

    /// What wave 1 recorded, byte for byte: plans 2569, backlog 4241, specs 4316, mixed 3819.
    ///
    /// A size is a cheap, independent reading of the same bytes — a renderer that regressed into a different
    /// shape would still have to hit the count to get past it, and the figure is the one the spec's rev 8
    /// states, so the two artefacts can be compared without running anything.
    static let recordedSizes = ["plans": 2569, "backlog": 4241, "specs": 4316, "mixed": 3819]

    /// T-PO-18 — the four benchmark lists encode byte-identical to the recorded outputs.
    ///
    /// The recorded `.toon` files are wave 1's own output, produced by its Python encoder before this
    /// package existed. They are the measurement the 19%-fewer-tokens verdict rests on: if the Swift path
    /// emitted anything else, the verdict would no longer describe what ships.
    @Test("T-PO-18 byte-identical to the recorded output", arguments: lists)
    func encodesAsRecorded(_ list: String) throws {
        let rows = try BenchmarkCorpus.rows(list)
        let recorded = try BenchmarkCorpus.recordedToon(list)

        let encoded = try AgentRenderer().encode(rows)

        #expect(encoded == recorded)
        #expect(Data(encoded.utf8).count == Self.recordedSizes[list])
    }

    /// T-PO-15 (the half this repository owns) — the adopted format round-trips every row of the corpus, no
    /// field lost.
    ///
    /// The other half — that the benchmark report carries every cell and applies its decision rule as
    /// written — is asserted where the report lives, by wave 1's own gate in `shikki`
    /// (`kagami test --scope ListEncodingBenchmark`). A copy of that report here would be a second source of
    /// truth for a measurement this package did not make.
    @Test("T-PO-15 the adopted format round-trips every row", arguments: lists)
    func roundTripsEveryRow(_ list: String) throws {
        let rows = try BenchmarkCorpus.rows(list)
        let text = try AgentRenderer().encode(rows)

        let decoded = try TOONDecoder().decode(TOONValue.self, from: Data(text.utf8))

        guard case .array(let original) = rows, case .array(let restored) = decoded else {
            Issue.record("\(list): the corpus and its round trip must both be arrays")
            return
        }
        #expect(original.count == restored.count)
        for (index, pair) in zip(original, restored).enumerated() {
            #expect(
                jsonModelEquals(pair.0, pair.1),
                "\(list) row \(index): \(pair.1) is not \(pair.0)")
        }
    }
}

// MARK: - The document mapping

@Suite("AgentRenderer — documents")
struct AgentRendererDocumentTests {

    private static let columns = [
        OutputColumn("Id", priority: .required),
        OutputColumn("Title"),
        OutputColumn("Open items", alignment: .trailing),
    ]

    private static func list(page: OutputPage? = nil, emptyMessage: String = "") -> OutputList {
        OutputList(
            columns: columns,
            rows: [OutputRow(["a1", "First", "2"]), OutputRow(["b2", "Second", "0"])],
            emptyMessage: emptyMessage,
            page: page)
    }

    /// A cell of an ``OutputList`` is text — the contract stringifies it before a renderer sees it — so a
    /// cell that LOOKS like a number is quoted. That is the format doing its job: unquoted, `2` would decode
    /// back as the integer 2 and the round trip would silently retype the column.
    @Test("a lone list is the bare root table, with slugged column keys")
    func soleListIsRootTabular() throws {
        let text = AgentRenderer().render(.list(Self.list()))

        #expect(
            text == """
                [2]{id,title,open_items}:
                  a1,First,"2"
                  b2,Second,"0"
                """)
    }

    @Test("a paged list keeps its page, so the bare form steps aside")
    func pagedListCarriesThePage() throws {
        let page = OutputPage(number: 2, size: 2, total: 7)
        let text = AgentRenderer().render(.list(Self.list(page: page)))

        #expect(
            text == """
                items[2]{id,title,open_items}:
                  a1,First,"2"
                  b2,Second,"0"
                page:
                  number: 2
                  size: 2
                  total: 7
                  next: 3
                """)
    }

    @Test("an empty list states why it is empty instead of rendering nothing")
    func emptyListKeepsItsMessage() throws {
        let empty = OutputList(columns: Self.columns, rows: [], emptyMessage: "no plans are in progress")
        let text = AgentRenderer().render(.list(empty))

        #expect(
            text == """
                items: []
                empty: no plans are in progress
                """)
    }

    @Test("a titled section nests, and a repeated block keeps both occurrences")
    func sectionsAndRepeatedBlocks() throws {
        let document = OutputDocument(sections: [
            OutputSection(blocks: [.message("first"), .message("second")]),
            OutputSection(title: "Run details", blocks: [.pairs([OutputPair("Exit code", "0")])]),
        ])

        let text = AgentRenderer().render(document)

        #expect(
            text == """
                message: first
                message_2: second
                run_details:
                  details:
                    exit_code: "0"
                """)
    }

    @Test("a ragged row is padded, never shifted left")
    func raggedRowsKeepTheirColumns() throws {
        let ragged = OutputList(columns: Self.columns, rows: [OutputRow(["a1"])])
        let text = AgentRenderer().render(.list(ragged))

        #expect(
            text == """
                [1]{id,title,open_items}:
                  a1,"",""
                """)
    }

    @Test("two columns that slug alike stay two columns")
    func duplicateColumnSlugsAreDistinct() throws {
        let list = OutputList(
            columns: [OutputColumn("Open items"), OutputColumn("open_items")],
            rows: [OutputRow(["1", "2"])])

        #expect(
            AgentRenderer().render(.list(list)) == """
                [1]{open_items,open_items_2}:
                  "1","2"
                """)
    }
}

// MARK: - structuredContent

@Suite("AgentRenderer — structuredContent")
struct AgentRendererStructuredContentTests {

    private static let document = OutputDocument.list(
        OutputList(
            columns: [OutputColumn("Id"), OutputColumn("Title")],
            rows: [OutputRow(["a1", "First"])],
            page: OutputPage(number: 1, size: 1, total: 3)))

    @Test("structuredContent is an object carrying the page envelope")
    func structuredContentIsTheEnvelope() throws {
        let payload = AgentRenderer().structuredContent(for: Self.document)

        #expect(payload["items"]?.arrayValue?.count == 1)
        #expect(payload["items"]?.arrayValue?.first?["id"]?.stringValue == "a1")
        #expect(payload["page"]?["number"]?.intValue == 1)
        #expect(payload["page"]?["total"]?.intValue == 3)
        #expect(payload["page"]?["next"]?.intValue == 2)
    }

    @Test("a bare-root document still reports an object, under `items`")
    func bareRootDocumentStillHasAnObjectPayload() throws {
        let document = OutputDocument.list(
            OutputList(columns: [OutputColumn("Id")], rows: [OutputRow(["a1"])]))
        let renderer = AgentRenderer()

        #expect(renderer.render(document).hasPrefix("[1]{id}:"))
        #expect(renderer.structuredContent(for: document).objectValue?.keys.sorted() == ["items"])
    }

    @Test("the tool result carries the TOON text AND the payload")
    func toolResultCarriesBoth() throws {
        let renderer = AgentRenderer()
        let result = renderer.toolResult(for: Self.document)

        let blocks = try #require(result["content"]?.arrayValue)
        #expect(blocks.count == 1)
        #expect(blocks[0]["type"]?.stringValue == "text")
        #expect(blocks[0]["text"]?.stringValue == renderer.render(Self.document))
        #expect(result.structuredContent == renderer.structuredContent(for: Self.document))
        #expect(result["isError"] == nil)
    }

    /// A strict call wraps a handler's result in a ``DispositionReport``; the wrapping copies the envelope,
    /// so a payload added by this renderer has to survive it. If it did not, `structuredContent` would work
    /// only on servers that never enabled strict calls.
    @Test("the payload survives a strict call's disposition report")
    func payloadSurvivesStrictWrapping() throws {
        let renderer = AgentRenderer()
        let result = renderer.toolResult(for: Self.document)

        let strict = DispositionReport(disposition: .satisfied, tool: "list_plans", ran: true)
            .attached(to: result)

        #expect(strict.structuredContent == renderer.structuredContent(for: Self.document))
        #expect(strict["content"]?.arrayValue?.count == 2)
        #expect(strict["isError"]?.boolValue == false)
    }

    @Test("an error result keeps its payload and says it failed")
    func errorResultKeepsItsPayload() throws {
        let result = ToolResultBuilder.error("refused", structuredContent: .object(["code": .string("E1")]))

        #expect(result["isError"]?.boolValue == true)
        #expect(result.structuredContent?["code"]?.stringValue == "E1")
    }
}

// MARK: - The fallback

@Suite("AgentRenderer — refusal")
struct AgentRendererFallbackTests {

    /// `render` cannot throw, so a value the encoder refuses must still produce the answer in some form.
    /// Nesting past the writer's depth limit is the refusal that is reachable from a document.
    @Test("a value the encoder refuses degrades to prose, not to silence")
    func refusedValueFallsBackToPlainText() throws {
        var deep = TOONValue.string("bottom")
        for _ in 0..<64 { deep = .array([deep]) }
        let renderer = AgentRenderer()

        #expect(throws: (any Error).self) { try renderer.encode(deep) }

        let document = OutputDocument.message("still said")
        #expect(renderer.render(document) == "message: still said")
    }
}

// MARK: - Benchmark corpus access

enum BenchmarkCorpus {

    /// Wave 1's frozen corpus and its recorded TOON, copied into this target's resources.
    ///
    /// The rows are read with ``OrderedJSONReader`` because the order of a row's keys IS the order of the
    /// table's columns in TOON § 9.3; a reader that lost it would compare against a different table.
    static func rows(_ list: String) throws -> TOONValue {
        try OrderedJSONReader.read(try Data(contentsOf: url(list, "json")))
    }

    static func recordedToon(_ list: String) throws -> String {
        let data = try Data(contentsOf: url(list, "toon"))
        return try #require(String(bytes: data, encoding: .utf8), "\(list).toon is not UTF-8")
    }

    private static func url(_ list: String, _ extension: String) throws -> URL {
        let resources = try #require(Bundle.module.resourceURL, "the test bundle has no resources")
        return resources.appending(components: "Fixtures", "benchmark", "\(list).\(`extension`)")
    }
}

// MARK: - JSON data-model equality

/// Compares by the JSON data model of TOON § 2 rather than by `==`.
///
/// One JSON number type meets two Swift cases, so a whole `Double` and the same `Int64` are the same value
/// here, and `-0` is `0`. Key order is not compared: § 9.3 fixes the column order, and the round trip is
/// asserted for content.
func jsonModelEquals(_ lhs: TOONValue, _ rhs: TOONValue) -> Bool {
    switch (lhs, rhs) {
    case (.null, .null): true
    case (.bool(let left), .bool(let right)): left == right
    case (.string(let left), .string(let right)): left.unicodeScalars.elementsEqual(right.unicodeScalars)
    case (.int(let left), .int(let right)): left == right
    case (.double(let left), .double(let right)): left == right || (left.isZero && right.isZero)
    case (.int(let left), .double(let right)), (.double(let right), .int(let left)): right == Double(left)
    case (.array(let left), .array(let right)):
        left.count == right.count && zip(left, right).allSatisfy { jsonModelEquals($0, $1) }
    case (.object(let left), .object(let right)):
        left.keys.count == right.keys.count
            && left.keys.allSatisfy { key in
                guard let counterpart = right[key], let mine = left[key] else { return false }
                return jsonModelEquals(mine, counterpart)
            }
    default: false
    }
}
