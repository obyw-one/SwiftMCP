import Foundation
import ShikkiPluginAPI
import SwiftMCPCore
import SwiftMCPServer
import ToonFormat

// MARK: - AgentRenderer

/// The renderer a model reads: an ``ShikkiPluginAPI/OutputDocument`` as TOON text beside a
/// `structuredContent` payload.
///
/// TOON is the verdict of the spec's own benchmark — equal task success to JSON (36/36 each), 19% fewer
/// payload tokens, lossless on every list of the corpus — and it is produced here by the official
/// `toon-format/toon-swift` package. **This module writes no TOON encoder and no TOON decoder.** Anything the
/// format owes, including nested field groups, is owed by that package; ``encode(_:)`` is the only place it
/// is called, so the renderer's output and the conformance suite's output come from one code path rather than
/// two that were written from the same description.
///
/// A plugin never constructs this type: it emits a document, and the host picks the renderer.
public struct AgentRenderer: OutputRenderer, Sendable {

    // MARK: - Encoding

    /// The TOON writer's two layout choices, carried as a value so a caller sets them once instead of on
    /// every call, and so the conformance fixtures can drive the same seam with their own.
    public struct Encoding: Sendable, Equatable {

        /// What separates two cells of a tabular row.
        public var delimiter: TOONEncoder.Delimiter
        /// Spaces per nesting level.
        public var indentSize: Int

        public init(delimiter: TOONEncoder.Delimiter = .comma, indentSize: Int = 2) {
            self.delimiter = delimiter
            self.indentSize = indentSize
        }

        /// Comma-delimited, two-space indent — the TOON defaults, and the shape the benchmark measured.
        public static let `default` = Encoding()
    }

    public let encoding: Encoding

    public init(encoding: Encoding = .default) {
        self.encoding = encoding
    }

    // MARK: - The encode seam

    /// Write a TOON value as text. **The one place this package calls the TOON encoder.**
    ///
    /// Throws whatever `TOONEncoder` throws — a value nested past its depth limit, a non-conforming float —
    /// so a caller sees the library's own refusal rather than a substitute of this module's invention.
    public func encode(_ value: TOONValue) throws -> String {
        try encode(value, encoding: encoding)
    }

    /// Write a TOON value with one call's own layout, for a caller that holds several.
    public func encode(_ value: TOONValue, encoding: Encoding) throws -> String {
        let encoder = TOONEncoder()
        encoder.delimiter = encoding.delimiter
        encoder.indentSize = encoding.indentSize
        let data = try encoder.encode(value)
        guard let text = String(bytes: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(
                value,
                EncodingError.Context(
                    codingPath: [],
                    debugDescription: "the TOON writer produced \(data.count) bytes that are not UTF-8"))
        }
        return text
    }

    // MARK: - OutputRenderer

    /// The document as TOON text, with no trailing newline.
    ///
    /// Falls back to `PlainTextRenderer` when the encoder refuses the value. The protocol cannot throw, and a
    /// renderer that answered an empty string would turn a refusal into silence — the reader would see an
    /// answer that is simply missing. Plain prose is a worse rendering, not a lost one.
    public func render(_ document: OutputDocument) -> String {
        guard let text = try? encode(toonValue(for: document)) else {
            return PlainTextRenderer().render(document)
        }
        return text
    }

    // MARK: - The document's data model

    /// The document as a TOON value.
    ///
    /// A document that is nothing but one non-empty, unpaged, untitled list becomes the ROOT array, which is
    /// the tabular form the benchmark measured (`[30]{id,title,…}:`) and the cheapest shape a model can be
    /// handed. Every other document becomes an object, because a message, a key-value block, a page or a
    /// second list has nowhere to live in a bare array.
    public func toonValue(for document: OutputDocument) -> TOONValue {
        if let list = document.soleBareList {
            return Self.rows(of: list)
        }
        return .object(Self.object(for: document))
    }

    /// The document as MCP `structuredContent`.
    ///
    /// Always an object, including for the single-list document that ``toonValue(for:)`` emits bare: MCP's
    /// `structuredContent` is an object, and a list arrives under `items` beside its `page`, which is the
    /// envelope the output contract already specifies for the JSON form.
    public func structuredContent(for document: OutputDocument) -> JSONValue {
        Self.json(.object(Self.object(for: document)))
    }

    /// The whole `tools/call` result: the TOON text a model reads and the payload a program reads, built by
    /// the server package's own builder so this renderer does not hand-write a second result envelope.
    public func toolResult(for document: OutputDocument) -> JSONValue {
        ToolResultBuilder.success(render(document), structuredContent: structuredContent(for: document))
    }
}

// MARK: - Document to TOON

extension AgentRenderer {

    fileprivate static func object(for document: OutputDocument) -> TOONObject {
        var builder = KeyedBuilder()
        for section in document.sections {
            guard let title = section.title, !title.isEmpty else {
                for block in section.blocks { builder.add(block) }
                continue
            }
            var nested = KeyedBuilder()
            for block in section.blocks { nested.add(block) }
            builder.put(slug(title, fallback: "section"), .object(nested.object))
        }
        return builder.object
    }

    fileprivate static func rows(of list: OutputList) -> TOONValue {
        let keys = uniqueKeys(list.columns.map { slug($0.title, fallback: "column") })
        return .array(
            list.rows.indices.map { row in
                var object = TOONObject()
                for column in keys.indices {
                    object[keys[column]] = .string(list.cell(row: row, column: column))
                }
                return .object(object)
            })
    }

    fileprivate static func page(_ page: OutputPage) -> TOONValue {
        .object([
            "number": .int(Int64(page.number)),
            "size": .int(Int64(page.size)),
            "total": .int(Int64(page.total)),
            "next": page.next.map { .int(Int64($0)) } ?? .null,
        ])
    }

    /// A key a TOON writer leaves unquoted: lowercase, with every other run of characters becoming one
    /// underscore. A quoted key costs tokens on every row of a table, which is the one thing this renderer
    /// exists to save.
    fileprivate static func slug(_ text: String, fallback: String) -> String {
        var out = ""
        var pendingSeparator = false
        for character in text.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                if pendingSeparator, !out.isEmpty { out.append("_") }
                pendingSeparator = false
                out.append(character)
            } else {
                pendingSeparator = true
            }
        }
        if let first = out.first, first.isNumber { out = "_" + out }
        return out.isEmpty ? fallback : out
    }

    fileprivate static func uniqueKeys(_ keys: [String]) -> [String] {
        var seen: Set<String> = []
        return keys.map { key in
            var candidate = key
            var suffix = 2
            while seen.contains(candidate) {
                candidate = "\(key)_\(suffix)"
                suffix += 1
            }
            seen.insert(candidate)
            return candidate
        }
    }
}

// MARK: - KeyedBuilder

/// Collects a document's blocks under stable key names, in the order they were declared.
///
/// A document may hold two messages or two lists; TOON keys are unique, so the second occurrence takes a
/// numeric suffix rather than overwriting the first.
private struct KeyedBuilder {

    private(set) var object = TOONObject()

    mutating func put(_ preferred: String, _ value: TOONValue) {
        var key = preferred
        var suffix = 2
        while object[key] != nil {
            key = "\(preferred)_\(suffix)"
            suffix += 1
        }
        object[key] = value
    }

    mutating func add(_ block: OutputBlock) {
        switch block {
        case .message(let text):
            put("message", .string(text))
        case .pairs(let pairs):
            var details = KeyedBuilder()
            for pair in pairs {
                details.put(AgentRenderer.slug(pair.key, fallback: "key"), .string(pair.value))
            }
            put("details", .object(details.object))
        case .list(let list):
            put("items", AgentRenderer.rows(of: list))
            if list.isEmpty, !list.emptyMessage.isEmpty {
                put("empty", .string(list.emptyMessage))
            }
            if let page = list.page {
                put("page", AgentRenderer.page(page))
            }
        }
    }
}

// MARK: - TOON to JSON

extension AgentRenderer {

    /// The same value as `JSONValue`, so the text form and `structuredContent` are two emissions of ONE
    /// mapping and cannot report different fields.
    fileprivate static func json(_ value: TOONValue) -> JSONValue {
        switch value {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .int(let number): Int(exactly: number).map { JSONValue.int($0) } ?? .double(Double(number))
        case .double(let number): .double(number)
        case .string(let text): .string(text)
        case .array(let items): .array(items.map(json))
        case .object(let object):
            .object(object.keys.reduce(into: [:]) { $0[$1] = json(object[$1] ?? .null) })
        }
    }
}

// MARK: - OutputDocument

extension OutputDocument {

    /// The one list this document is, when it is nothing else: no section title, no second block, no page and
    /// at least one row. `nil` otherwise.
    fileprivate var soleBareList: OutputList? {
        guard sections.count == 1, sections[0].title == nil, sections[0].blocks.count == 1,
            case .list(let list) = sections[0].blocks[0], list.page == nil, !list.isEmpty
        else { return nil }
        return list
    }
}
