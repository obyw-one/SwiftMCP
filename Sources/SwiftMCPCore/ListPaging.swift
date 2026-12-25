// ListPaging.swift — a list tool answers one page, and the page is built from ROWS.
//
// Lifted from ShikkiMCP's private `ListPaging` (spec 79ab96de W5) with one deliberate change:
// that version reconstructed its rows by decoding `content[0].text` as JSON, and so was coupled
// to how the result happened to be rendered. When W3 made list answers render as TOON, the
// decode failed, `paged` returned the result untouched, and paging silently switched itself off
// for every tool that had it — no error, no failing test, because the fall-through is also the
// legitimate "this is not a list" path.
//
// So the type below never parses a rendering. It takes rows and answers a page. Whoever renders
// the page afterwards — JSON, TOON, anything later — cannot break the paging.

import enum CoreKit.JSONValue
import Foundation

// MARK: - Detail

/// How much of each row a page carries.
public enum ListDetail: String, CaseIterable, Sendable, Codable {
    /// Long fields cut, with `truncated` naming them — the default for a page of many rows.
    case summary
    /// Rows whole.
    case full

    public static let argumentKey = "detail"
}

// MARK: - Cursor

/// An opaque page cursor: the tool it belongs to, and where that page starts.
///
/// Carries the tool name so a cursor from one list cannot be replayed against another, which
/// would silently answer the wrong rows from the right offset.
public struct ListCursor: Sendable, Equatable {
    public let tool: String
    public let offset: Int

    public init(tool: String, offset: Int) {
        self.tool = tool
        self.offset = offset
    }

    /// `<tool>:<offset>` as lowercase hex. Opaque to a caller by intent: the only supported use
    /// is handing it back, so the encoding stays free to change.
    ///
    /// Hex rather than base64url because base64's alphabet contains `+` and `/`, and a token is
    /// a thing callers paste into URLs and shells. Hex doubles a short string and is safe
    /// everywhere, which is the better trade for a cursor of a few dozen characters.
    public var token: String {
        Data("\(tool):\(offset)".utf8).map { String(format: "%02x", $0) }.joined()
    }

    /// The cursor a token names, or nil when it is malformed OR belongs to another tool.
    ///
    /// The tool is matched, not just parsed: replaying one list's cursor against another would
    /// answer the wrong rows from a perfectly valid offset, which no caller could detect.
    public init?(token: String, tool: String) {
        let digits = Array(token)
        guard !digits.isEmpty, digits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(digits[index...index + 1]), radix: 16) else { return nil }
            bytes.append(byte)
        }
        guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        // WHY: last, not first — a tool name may contain the separator even though none does today.
        guard let separator = text.lastIndex(of: ":") else { return nil }
        let name = String(text[text.startIndex..<separator])
        guard name == tool, let offset = Int(text[text.index(after: separator)...]), offset >= 0
        else { return nil }
        self.init(tool: name, offset: offset)
    }
}

// MARK: - Request and page

/// What a caller asked of a list: where to start, how many, and how much of each row.
public struct ListPageRequest: Sendable, Equatable {
    public let tool: String
    public let offset: Int
    public let limit: Int
    public let detail: ListDetail

    public init(tool: String, offset: Int = 0, limit: Int, detail: ListDetail = .summary) {
        self.tool = tool
        self.offset = max(0, offset)
        self.limit = max(0, limit)
        self.detail = detail
    }
}

/// One page of rows, and what a caller needs to ask for the next.
public struct ListPage: Sendable, Equatable {
    public let rows: [JSONValue]
    public let offset: Int
    public let total: Int
    public let detail: ListDetail
    public let next: ListCursor?

    public var isSummary: Bool { detail == .summary }

    public init(rows: [JSONValue], offset: Int, total: Int, detail: ListDetail, next: ListCursor?) {
        self.rows = rows
        self.offset = offset
        self.total = total
        self.detail = detail
        self.next = next
    }
}

/// Why a caller's paging arguments were refused. Typed rather than a bare string so a tool can
/// put the text in its own error envelope without the compiler losing track of what it is.
public struct ListPagingProblem: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

// MARK: - Paging

public enum ListPaging {
    /// Characters a field may hold in a `summary` page before it is cut.
    public static let summaryFieldCharacters = 200

    /// How deep `summary` looks for a long field.
    ///
    /// Rows are records, and the prose that costs a page is routinely one level down in a
    /// `metadata` or `payload` object. Cutting only the top level leaves the largest field in
    /// the row untouched, which is a pager that reports a summary and saves nothing.
    public static let summaryDepth = 2

    /// The `_meta` key the page block is reported under.
    public static let metaKey = "page"

    /// The rows of one page, cut from `rows` at the request's offset.
    ///
    /// Returns every row when `detail` is `.full` and the limit covers them, so an unpaged call
    /// and a full-detail page of the same size answer the SAME rows — the property the tests
    /// pin, and the one a caller relies on when it stops paging.
    /// - Parameter fetch: how a caller reads ONE row whole, given that row — added to any row
    ///   that was cut, under `fetch`. A model shown a trimmed row needs to be told the way back
    ///   to the full one; without it, `truncated` names a loss with no remedy.
    public static func page(
        _ request: ListPageRequest, rows: [JSONValue],
        fetch: (@Sendable (JSONValue) -> String?)? = nil
    ) -> ListPage {
        let total = rows.count
        guard request.offset < total, request.limit > 0 else {
            return ListPage(
                rows: [], offset: min(request.offset, total), total: total,
                detail: request.detail, next: nil)
        }
        let end = min(request.offset + request.limit, total)
        let window = Array(rows[request.offset..<end])
        let shown = request.detail == .summary ? window.map { summarised($0, fetch: fetch) } : window
        let next = end < total ? ListCursor(tool: request.tool, offset: end) : nil
        return ListPage(
            rows: shown, offset: request.offset, total: total, detail: request.detail, next: next)
    }

    /// A row with its long string fields cut, `truncated` naming which, and `fetch` saying how
    /// to read the row whole.
    ///
    /// Only STRINGS are cut, at any depth up to ``summaryDepth``. A number or a bool is left
    /// alone — cutting those changes their value rather than shortening it — and a nested object
    /// is descended into rather than trimmed, so the row keeps its shape and a reader of
    /// `metadata.status` still finds it where it was. A cut field is named by its full dotted
    /// path, because `body` alone does not say which of two `body` fields was shortened.
    static func summarised(
        _ row: JSONValue, fetch: (@Sendable (JSONValue) -> String?)? = nil
    ) -> JSONValue {
        guard case .object(let fields) = row else { return row }
        var truncated: [String] = []
        var cut = shorten(fields, path: "", depth: 0, truncated: &truncated)
        guard !truncated.isEmpty else { return .object(cut) }
        cut["truncated"] = .array(truncated.sorted().map { .string($0) })
        if let hint = fetch?(row) { cut["fetch"] = .string(hint) }
        return .object(cut)
    }

    private static func shorten(
        _ fields: [String: JSONValue], path: String, depth: Int, truncated: inout [String]
    ) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for (key, value) in fields {
            let name = path.isEmpty ? key : "\(path).\(key)"
            switch value {
            case .string(let text) where text.count > summaryFieldCharacters:
                result[key] = .string(String(text.prefix(summaryFieldCharacters)) + "…")
                truncated.append(name)
            case .object(let nested) where depth + 1 < summaryDepth:
                result[key] = .object(
                    shorten(nested, path: name, depth: depth + 1, truncated: &truncated))
            default:
                result[key] = value
            }
        }
        return result
    }

    /// The `_meta` block describing a page, for a program.
    public static func meta(_ page: ListPage) -> JSONValue {
        .object([
            "returned": .integer(Int64(page.rows.count)),
            "offset": .integer(Int64(page.offset)),
            "total": .integer(Int64(page.total)),
            "detail": .string(page.detail.rawValue),
            "next_cursor": page.next.map { .string($0.token) } ?? .null,
        ])
    }

    /// The same facts in one line of prose, for a model.
    ///
    /// In the result text and not only in `_meta`, because a model never sees `_meta` — a page
    /// a model cannot tell is a page is how a caller concludes there are no more rows.
    public static func note(_ page: ListPage) -> String {
        guard page.total > 0 else { return "No rows." }
        var note = "Rows \(page.offset + 1)-\(page.offset + page.rows.count) of \(page.total)."
        if page.isSummary {
            note += " Long fields are cut; `truncated` names them, detail=\"full\" returns rows whole."
        }
        note += page.next.map { " Next page: cursor=\"\($0.token)\"." } ?? " No more pages."
        return note
    }

    // MARK: Schema

    /// The `limit`, `cursor` and `detail` properties, so every paging tool spells them once.
    public static func schemaProperties(defaultLimit: Int) -> [String: JSONValue] {
        [
            "limit": .object([
                "type": .string("integer"),
                "description": .string("Rows per page (default \(defaultLimit))."),
            ]),
            "cursor": .object([
                "type": .string("string"),
                "description": .string("Cursor from the previous page; omit for the first."),
            ]),
            ListDetail.argumentKey: .object([
                "type": .string("string"),
                "enum": .array(ListDetail.allCases.map { .string($0.rawValue) }),
                "description": .string(
                    "summary (default) cuts long fields; full returns rows whole."),
            ]),
        ]
    }

    /// The request a caller's arguments describe, or the reason they do not.
    ///
    /// An unknown `detail` and a cursor belonging to another tool are REFUSED rather than
    /// defaulted: both mean the caller believes something untrue about the page it is getting.
    public static func request(
        tool: String, arguments: JSONValue?, defaultLimit: Int
    ) -> Result<ListPageRequest, ListPagingProblem> {
        let fields = arguments?.objectValue ?? [:]
        var detail = ListDetail.summary
        if let raw = fields[ListDetail.argumentKey]?.stringValue {
            guard let known = ListDetail(rawValue: raw) else {
                return .failure(
                    ListPagingProblem(
                        "Invalid detail '\(raw)'. Must be one of: "
                            + ListDetail.allCases.map(\.rawValue).joined(separator: ", ")))
            }
            detail = known
        }
        var offset = 0
        if let token = fields["cursor"]?.stringValue {
            guard let cursor = ListCursor(token: token, tool: tool) else {
                return .failure(
                    ListPagingProblem("Invalid cursor for \(tool). Omit it to start again."))
            }
            offset = cursor.offset
        }
        let limit = fields["limit"]?.intValue ?? defaultLimit
        return .success(
            ListPageRequest(tool: tool, offset: offset, limit: limit, detail: detail))
    }
}
