import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import Testing

@testable import SwiftMCPCore

private func rows(_ count: Int, longField: Bool = false) -> [JSONValue] {
    (0..<count).map { index in
        var fields: [String: JSONValue] = ["id": .string("row-\(index)"), "n": .integer(Int64(index))]
        if longField {
            fields["body"] = .string(String(repeating: "x", count: 500))
            fields["metadata"] = .object([
                "status": .string("in_progress"),
                "body": .string(String(repeating: "y", count: 50_000)),
            ])
        }
        return .object(fields)
    }
}

@Suite("ListPaging — a page is built from rows, never from a rendering")
struct ListPagingTests {

    // MARK: The property the ShikkiMCP original lost

    @Test("a full-detail page large enough for everything equals one unpaged call")
    func aFullPageEqualsTheWholeList() {
        let all = rows(25)
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 100, detail: .full), rows: all)
        #expect(page.rows == all)
        #expect(page.next == nil)
        #expect(page.total == 25)
    }

    @Test("walking every page returns each row once, in order")
    func pagesReassembleTheList() {
        let all = rows(25)
        var seen: [JSONValue] = []
        var cursor: ListCursor?
        var guard_ = 0
        repeat {
            let page = ListPaging.page(
                ListPageRequest(tool: "t", offset: cursor?.offset ?? 0, limit: 10, detail: .full),
                rows: all)
            seen += page.rows
            cursor = page.next
            guard_ += 1
        } while cursor != nil && guard_ < 10
        #expect(seen == all)
        #expect(guard_ == 3)
    }

    @Test("the last page says there are no more")
    func theLastPageHasNoCursor() {
        let page = ListPaging.page(ListPageRequest(tool: "t", offset: 20, limit: 10), rows: rows(25))
        #expect(page.rows.count == 5)
        #expect(page.next == nil)
        #expect(ListPaging.note(page).contains("No more pages"))
    }

    @Test("an offset past the end answers nothing rather than failing")
    func pastTheEndIsEmpty() {
        let page = ListPaging.page(ListPageRequest(tool: "t", offset: 99, limit: 10), rows: rows(5))
        #expect(page.rows.isEmpty)
        #expect(page.next == nil)
    }

    @Test("an empty list is a page of nothing, and says so")
    func emptyIsAPage() {
        let page = ListPaging.page(ListPageRequest(tool: "t", limit: 10), rows: [])
        #expect(page.total == 0)
        #expect(ListPaging.note(page) == "No rows.")
    }

    // MARK: Summary detail

    @Test("summary cuts long strings and names them in `truncated`")
    func summaryCutsAndNames() {
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 1, detail: .summary), rows: rows(3, longField: true))
        let row = try! #require(page.rows.first?.objectValue)
        #expect(row["body"]?.stringValue?.count == ListPaging.summaryFieldCharacters + 1)
        // WHY: the fixture carries a long field at each level, so both cuts appear, each by path.
        #expect(row["truncated"] == .array([.string("body"), .string("metadata.body")]))
    }

    @Test("summary cuts a NESTED long field and names its dotted path")
    func summaryReachesIntoNestedObjects() throws {
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 1, detail: .summary), rows: rows(1, longField: true))
        let row = try #require(page.rows.first?.objectValue)
        let metadata = try #require(row["metadata"]?.objectValue)
        #expect(metadata["body"]?.stringValue?.count == ListPaging.summaryFieldCharacters + 1)
        #expect(row["truncated"] == .array([.string("body"), .string("metadata.body")]))
    }

    @Test("a nested object keeps its shape, so a reader of metadata.status still finds it")
    func nestedShapeSurvives() throws {
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 1, detail: .summary), rows: rows(1, longField: true))
        let row = try #require(page.rows.first?.objectValue)
        #expect(row["metadata"]?.objectValue?["status"] == .string("in_progress"))
    }

    @Test("a cut row carries `fetch` — naming a loss with no remedy is worse than not cutting")
    func fetchHintIsAdded() throws {
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 1, detail: .summary), rows: rows(1, longField: true),
            fetch: { row in "plan_get(id: \"\(row["id"]?.stringValue ?? "")\")" })
        let row = try #require(page.rows.first?.objectValue)
        #expect(row["fetch"] == .string("plan_get(id: \"row-0\")"))
    }

    @Test("a row that was NOT cut carries no fetch hint — there is nothing to fetch")
    func uncutRowsHaveNoHint() throws {
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 1, detail: .summary), rows: rows(1),
            fetch: { _ in "should-not-appear" })
        #expect(page.rows.first?.objectValue?["fetch"] == nil)
        #expect(page.rows.first?.objectValue?["truncated"] == nil)
    }

    @Test("summarising bounds the page: 50 000 characters of nested prose do not travel")
    func summaryActuallyShrinksThePage() throws {
        let big = rows(10, longField: true)
        let whole = try JSONCodec().encode(JSONValue.array(big)).count
        let page = ListPaging.page(ListPageRequest(tool: "t", limit: 10, detail: .summary), rows: big)
        let paged = try JSONCodec().encode(JSONValue.array(page.rows)).count
        #expect(paged < whole / 20, "summary page \(paged) vs whole \(whole)")
    }

    @Test("summary leaves short strings, numbers and ids alone")
    func summaryOnlyCutsWhatIsLong() {
        let page = ListPaging.page(
            ListPageRequest(tool: "t", limit: 1, detail: .summary), rows: rows(1, longField: true))
        let row = try! #require(page.rows.first?.objectValue)
        #expect(row["id"] == .string("row-0"))
        #expect(row["n"] == .integer(0))
    }

    @Test("full returns the row whole, with no `truncated` key invented")
    func fullIsUntouched() {
        let all = rows(1, longField: true)
        let page = ListPaging.page(ListPageRequest(tool: "t", limit: 1, detail: .full), rows: all)
        #expect(page.rows == all)
        #expect(page.rows.first?.objectValue?["truncated"] == nil)
    }

    // MARK: Cursors

    @Test("a cursor round-trips through its token")
    func cursorRoundTrips() {
        let cursor = ListCursor(tool: "spec_list", offset: 40)
        #expect(ListCursor(token: cursor.token, tool: "spec_list") == cursor)
    }

    @Test("a cursor minted for one tool is refused by another — the rows would be wrong")
    func cursorsDoNotCrossTools() {
        let cursor = ListCursor(tool: "spec_list", offset: 40)
        #expect(ListCursor(token: cursor.token, tool: "wave_list") == nil)
    }

    @Test("a malformed token is refused rather than read as offset 0")
    func malformedTokenIsRefused() {
        #expect(ListCursor(token: "not-a-cursor", tool: "t") == nil)
        #expect(ListCursor(token: "", tool: "t") == nil)
    }

    @Test("a token is hex, so it is safe in a URL or a shell with no escaping")
    func tokenIsUrlSafe() {
        let token = ListCursor(tool: "a-tool-with-a-long-name", offset: 7).token
        #expect(token.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    @Test("a token that is not hex, or an odd number of digits, is refused")
    func nonHexIsRefused() {
        #expect(ListCursor(token: "zzzz", tool: "t") == nil)
        #expect(ListCursor(token: "abc", tool: "t") == nil)
    }

    // MARK: Request parsing

    @Test("absent arguments mean the default limit and summary detail")
    func defaultsAreSummaryAndTheGivenLimit() throws {
        let request = try ListPaging.request(tool: "t", arguments: nil, defaultLimit: 10).get()
        #expect(request.limit == 10)
        #expect(request.detail == .summary)
        #expect(request.offset == 0)
    }

    @Test("an unknown detail is REFUSED, not defaulted — the caller believes something untrue")
    func unknownDetailIsRefused() {
        let result = ListPaging.request(
            tool: "t", arguments: .object(["detail": .string("brief")]), defaultLimit: 10)
        guard case .failure(let problem) = result else {
            Issue.record("expected a refusal")
            return
        }
        #expect(problem.message.contains("brief"))
        #expect(problem.message.contains("summary"))
    }

    @Test("a cursor from another tool is refused with a message that says what to do")
    func foreignCursorIsRefused() {
        let token = ListCursor(tool: "other", offset: 10).token
        let result = ListPaging.request(
            tool: "t", arguments: .object(["cursor": .string(token)]), defaultLimit: 10)
        guard case .failure(let problem) = result else {
            Issue.record("expected a refusal")
            return
        }
        #expect(problem.message.contains("Omit it to start again"))
    }

    @Test("a caller's own limit wins over the default")
    func callerLimitWins() throws {
        let request = try ListPaging.request(
            tool: "t", arguments: .object(["limit": .integer(3)]), defaultLimit: 10).get()
        #expect(request.limit == 3)
    }

    // MARK: Reporting

    @Test("the note tells a MODEL the page is a page — it never sees _meta")
    func theNoteCarriesTheFacts() {
        let page = ListPaging.page(ListPageRequest(tool: "t", limit: 10), rows: rows(25))
        let note = ListPaging.note(page)
        #expect(note.contains("Rows 1-10 of 25"))
        #expect(note.contains("cursor="))
    }

    @Test("the meta block carries the same facts for a program")
    func metaCarriesTheFacts() {
        let page = ListPaging.page(ListPageRequest(tool: "t", limit: 10), rows: rows(25))
        let meta = ListPaging.meta(page).objectValue
        #expect(meta?["returned"] == .integer(10))
        #expect(meta?["total"] == .integer(25))
        #expect(meta?["offset"] == .integer(0))
        #expect(meta?["next_cursor"] != .null)
    }

    @Test("the schema offers limit, cursor and detail, with detail's values enumerated")
    func schemaOffersTheThreeArguments() {
        let properties = ListPaging.schemaProperties(defaultLimit: 10)
        #expect(properties.keys.sorted() == ["cursor", "detail", "limit"])
        #expect(
            properties["detail"]?.objectValue?["enum"]
                == .array([.string("summary"), .string("full")]))
    }
}
