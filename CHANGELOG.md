# Changelog

## 0.21.0 (2026-12-30): a tool input may declare the schema of an object-valued argument

MINOR, pre-1.0, additive. No existing conformance changes behaviour.

- **`MCPNestedArgumentSchemas`**, a third schema hook alongside the two that
  already exist. `MCPArgumentConstraining` merges keywords *into* an argument's
  property, and `MCPSchemaRefining` writes object-level keywords after
  `properties` is set — so neither can describe an argument whose value is
  itself an object, because the nested shape must REPLACE the property rather
  than add keywords to it. The new hook runs before `properties` is written and
  only for an argument the probe already produced, so sibling properties are
  untouched.
- The ShellKit floor moves 0.16.0 -> 0.21.0.

## 0.20.0 (2026-12-27): three platform and concurrency repairs, one additive auth field

A repair release. Three of the four changes fix defects that shipped in 0.16.0 through 0.19.0; the fourth adds an optional field to the device-signature header. No source break.

**Platforms: watchOS joins the matrix, and the Apple break is fixed.** 0.16.0 through 0.19.0 do not build for iOS, tvOS or visionOS, although all three have been declared since 0.16.0. `MCPRequestAuthorization` consumed `StreamableRequestHead`, a type declared inside `#if os(macOS) || os(Linux)`, without carrying that guard itself, so the file compiled only where the type existed. The guard now matches, and watchOS is declared alongside the rest.

**Client: one request owns the stdio transport at a time.** Concurrent calls on a single stdio client could park a caller forever — not a slowdown and not a lost reply, but a permanently blocked continuation. `MCPStdioToolClient` serialised nothing while `MCPLineMailbox` holds a single slot, so a second concurrent request could take the reply the first was waiting on. Requests are now serialised over the transport.

**Core: Linux builds again.** `SwiftMCPCore` imported CryptoKit, which does not exist on Linux.

**Auth: the device-signature header carries an optional nonce.** An additive field; an absent or empty value is dropped rather than being treated as a used nonce.

## 0.19.0 (2026-12-26): one schema derivation, reachable without being a tool

`TypedMCPTool.inputSchema` applied the `CodingKeys.help` decoration inside itself, which a type
could only reach by BEING a tool. A contract type that merely describes a call — the kind a server
shares with its clients — had no way to derive the schema the server advertises, so ShikkiMCP grew
a second copy of the decoration to work around it. Two spellings of one derivation drift, and the
one a client's model reads is the one nobody tests.

### Added: `MCPToolInput.derivedSchema`

The derivation now lives in `SwiftMCPCore` and `TypedMCPTool.inputSchema` calls it, so there is one
decoration rather than two. No new dependency: `SwiftMCPCore` already links CoreKit and
`ToolSchemaProbe` already speaks `JSONValue`.

Two protocols come with it, for what a `Decodable` cannot express:

- `MCPArgumentConstraining` — bounds per argument, keyed by wire name. The probe reads a field's
  TYPE, not what makes a value valid: that a reason may not be empty, or a lease lasts 30s to a day.
- `MCPSchemaRefining` — keywords about the OBJECT. A rule relating two arguments has no property to
  live on; `anyOf` across `content_md` / `content_sha256` is the case that forced it.

`SchemaKeyword` names the JSON Schema words the derivation writes, so a keyword is spelled once.

### Changed: `required` is always written, and sorted

A no-argument tool now advertises `"required": []` where the keyword was previously omitted. The
two are semantically identical in JSON Schema, but the bytes differ — the reason this is a minor
rather than a patch. The probe omitted the keyword when empty, so a client could not tell "nothing
is required" from "the server did not say", and a tool's schema could not be byte-equal to its
input's `derivedSchema`. Sorted because a set has no order.

Every `TypedMCPTool` picks up the bounds and object rules for free; no call site changes.

### Fixed: `SwiftMCPCoreTests` could not compile

`ResultPointerTests.swift` carried `@testable import SwiftMCPServer` while the target declares only
`SwiftMCPCore`, `CoreKit` and `CoreKitTestSupport` — an import left behind by 0.18.0's move of the
result pointer INTO Core. It is vestigial, and `kagami test --scope SwiftMCPCore` could not build
until it went.

## 0.18.0 (2026-12-25): the pointer moves to Core, the pager stops losing the big field

Additive, and every default is 0.17.0's behaviour. This is what 0.17.0 needed before its first
two consumers could actually take it — found by attempting the consumption, not by review.

### Moved: the result pointer now lives in `SwiftMCPCore`

`ResultPointer`, `PointerPolicy`, `ResultStore`, `InMemoryResultStore`, `PointerGate`,
`PointerGatedTool`, `FetchResultTool` and `DescribeToolTool` move from `SwiftMCPServer` to
`SwiftMCPCore`. No API changes, so a consumer that already linked Server keeps compiling.

The reason is the consumer W6 asks to delete its private copy. shikki-chat-mcp is a GATEWAY and
depends on `SwiftMCPCore` **alone**, deliberately: "SwiftMCPServer is deliberately NOT a
dependency: transports (stdio, HTTP, in-process) belong to the downstream binary that hosts this
gateway. Only the shared vocabulary lives here." A result pointer is shared vocabulary — it needs
`JSONValue`, the `MCPTool` protocol and a hash, and nothing a transport owns. Shipped in Server it
was unreachable by the one repo that was supposed to adopt it.

### Added: `ResultFetch.answer`, and a gate that names the right tool

- **`ResultFetch.answer(arguments:store:toolName:)`** is the whole body of `fetch_result`,
  callable on its own. A gateway namespaces its tools, so it must keep serving
  `chat.fetch_result`; renaming that would break every editor configured against it. What it
  needs to stop duplicating is the LOGIC — the id check, the three failure modes, the window —
  not the thirty-line shell. `FetchResultTool` is now that shell.
- **`PointerGate(retrievalToolName:)`** — the envelope tells a model how to read the payload
  back, and 0.17.0 hard-coded `fetch_result` there. On a gateway that is a call the server does
  not have, so the gate now takes the name of the tool that serves it.

### Fixed: `summary` detail only cut top-level strings

The pager this was lifted from descended into a row's nested object and named each cut field by
its dotted path. The lifted version cut only the top level, so a row whose prose sits in
`metadata.body` — which is where it sits, for plans and for backlog items — came back with its
50 000-character field **untouched**: a page that reported a summary and saved nothing.

- `summarised` now descends to `ListPaging.summaryDepth` (2) and names cuts by path
  (`metadata.body`), so a reader of `metadata.status` still finds it where it was.
- `page(_:rows:fetch:)` takes an optional per-row `fetch` hint, added to any row that was cut.
  Naming a loss in `truncated` without saying how to read the row whole is worse than not
  cutting it.

### Changed: NetKit floor is 3.5.0 (#39)

NetKit 3.5.0 consumes CoreKit's `LockedState` instead of its own lock primitive.

## 0.17.0 (2026-12-25): a cheap catalogue, a bulky result that waits outside the context, and a list that pages

Additive. Every default is the current behaviour: a server that opts into nothing reads and
answers exactly as it does today. Spec 79ab96de W5 — all three of these existed privately in a
downstream repo, and the point of lifting them is that the next server does not write a fourth.

### Added: `MCPTool.summary` and `ToolListing`

A tool declares a one-line `summary` (at most `MCPToolSummary.maximumCharacters` = 120) beside
its full `description`. A server built with `toolListing: .summaries` sends the summary in the
catalogue's description field; `DescribeToolTool` (`describe_tool`) serves the full text and
schema for the one tool a caller has actually chosen.

- **`.full` is the default.** This changes what every client of a server reads, so it is opted
  into per server, never inherited.
- **A tool with no summary still lists its full description.** Blanking it would turn a missing
  line into a tool a model cannot understand at all; `MCPServer.doctor()` reports the omission
  instead, and only on a server that lists summaries — where it is actually load-bearing.
- **`inputSchema` stays in `tools/list`.** MCP requires it, and a client cannot build a valid
  call without it. The saving is on prose, which is where the bytes are.
- **The saving is proportional to how long the descriptions are.** Measured on this repo's own
  `swift-lsp-mcp`: 4 tools, 907-byte `tools/list`, of which 177 bytes are descriptions and 491
  are schemas — summaries save nothing there, which is precisely why a small server should
  leave the default alone.
- `MCPToolDescriptor.CodingKeys` is now explicit and **excludes** `summary`. The synthesised key
  set would otherwise have added it to every encoded descriptor the moment the property existed.

### Added: `PointerGate`, `ResultStore` and `fetch_result`

A result over `PointerPolicy.thresholdBytes` (default 4 096) is stored and replaced by head +
pointer + the exact retrieval call. `FetchResultTool` reads it back whole or by `offset`/`length`.

- **The gate fails OPEN at every step.** A store that refuses, a result it cannot read: each
  returns the ORIGINAL answer. An optimisation that can lose a caller's answer is a bug.
- **An error is never stored**, however bulky — a caller must see what went wrong.
- **The store is a protocol**, not a CoreKit `AsyncCacheRepository`, so `SwiftMCPServer` keeps
  the dependencies it already had. `InMemoryResultStore` ships for servers and tests that want
  no backing; a consumer that wants a disk cache supplies its own.
- Pointer ids are content-addressed (`res_` + 16 hex of SHA-256) and **validated at the door**,
  because the id becomes a path in any file-backed store.

### Added: `ListPaging`

`ListPaging.page(_:rows:)` cuts a list to one page, with `summary` detail trimming long string
fields and naming them in `truncated`.

- **It pages over ROWS, never over a rendering.** The implementation this was lifted from
  rebuilt its rows by decoding `content[0].text` as JSON, which coupled it to how the result
  happened to be rendered: when that repo's list answers became TOON the decode failed, the
  pager returned the result untouched, and paging silently switched itself off — no error, no
  red test, because that fall-through is also the legitimate "not a list" path.
- A full-detail page large enough for the list **equals one unpaged call**, which is the
  property a caller relies on when it stops paging, and it is pinned by a test.
- Cursors are hex, carry their tool, and are **refused when replayed against another tool** —
  a foreign cursor would answer the wrong rows from a perfectly valid offset.

## 0.16.0 (2026-12-24): the Streamable HTTP server answers only an authorised client

Additive. No public API is removed, and a server that does not wire an authorizer keeps its
current behaviour — the gate is a component you adopt, not a check inserted into
`StreamableHTTPHandler`'s existing path.

### Added: `MCPAuthorizationGate`

The Streamable HTTP server W3 shipped had no authorisation surface at all. This adds one.

- **Identity first, then capability**, and the order is the point. Asking "may this caller
  write" before establishing *who* it is answers the wrong question.
- `unauthorised` maps to **401**, `capabilityNotGranted` to **403**. The split is the useful
  part: 401 says the caller proved nothing, so authenticating would help; 403 says the caller
  is known and merely lacks the scope, so presenting the same token again never will.
  Collapsing both to 403 sends a client round a retry loop that cannot succeed.
- `MCPRequestAuthorizing` is the seam. `MCPAuthorization` and `DeviceSignatureHeader` carry
  the presented identity.

### Two fail-closed defaults

- **`DenyAllAuthorizer` is the gate's default**, so a gate constructed without an authorizer
  refuses everything. The alternative — allow-all on loopback — is correct right up until
  somebody binds the server to another interface.
- **An unannotated tool is a WRITER.** A default of `.read` would make every tool added later
  callable by a read token until somebody remembered to annotate it. The default earned itself
  immediately: all four `SwiftLSPMCP` tools — `hover`, `definition`, `references`,
  `diagnostics` — were unannotated and are now declared explicitly.

### SwiftMCP does NOT gain HankoCore

The spec names a Hanko capability token and the obvious reading is to verify it here. That
would put a product's auth kit inside a general MCP library. The gate takes an authorizer
instead, and the product supplies one.

### Fixed before it shipped: `capability` is optional on the wire

`MCPToolDescriptor` has synthesised `Codable`, so adding `capability` as a non-optional stored
property silently made it a **required wire key** — and every `tools/list` reply from a server
that predates this release lacks it. `SwiftMCPClient` went 28/32, and all four failures were
tests that decode a `tools/list` reply. `capability` is now optional on the wire, and its
absence decodes to `.write`: a server that never told us what a tool does has not told us it
is safe.

## 0.15.0 (2026-12-24): an MCP tool client over a server's stdin and stdout

Additive. No public API is removed, and no existing client changes behaviour.

### Added: `MCPStdioToolClient`

The transport that was missing. `MCPToolClient` already had an in-process and an HTTP
implementation; this is the one that speaks to a server over its **stdin and stdout**,
which is how most MCP servers are actually run.

- `MCPStdioToolClient` is an `actor` conforming to `MCPToolClient`, so `listTools()`,
  `call(tool:arguments:)` and the typed `call(_:)` from 0.14.0's `MCPToolContract` all
  work over a spawned process with no call-site change.
- `Timeouts` separates the handshake from the request — `handshake: .seconds(60)`,
  `request: .seconds(120)` — because a cold server's first response and its later ones
  are not the same wait, and one timeout for both either kills a slow start or hides a
  hang.
- `MCPStdioClientError` is `Equatable` and `CustomStringConvertible`, so a failure can
  be asserted on in a test and read by a human.
- `close()` is explicit rather than left to deinitialisation.

### Added: `MCPLineTransport`

The seam under that client: a protocol over newline-delimited framing, with
`isAlive` and `diagnosticTail`. The tail is the point — when a server dies during a
handshake, the useful evidence is what it wrote to stderr before it went, and a
transport that discards it turns a diagnosable failure into a timeout.

## 0.14.0 (2026-12-19): one tool contract for the server and every client

Additive. No public API is removed.

### Added: `MCPToolContract`

A tool declared once, for both sides of the wire. The struct is the call: its properties are the arguments, its
`Output` is the answer, and its `toolName` is a case of the server's own enum, never a loose string. It names no server
and no transport, so the contracts of a particular server live in that server's own package.

- `MCPToolClient.call(_:)` is the client half: `client.call(SaveNote(content: "..."))` answers `SaveNote.Output`, on any
  client (in process, stdio, HTTP).
- `MCPContractTool` is the server half: a `TypedMCPTool` whose input is the contract. Only `description` and
  `run(_:context:)` are left to write; the name and the advertised schema come from the contract.
- `MCPNoArgumentContract` is the contract of a tool that takes no argument.

### Added: `MCPToolCallError`

Three failures that a caller treats differently are three cases, each naming the tool:

- an input that cannot be encoded, or that is not a JSON object, is refused before anything is sent
  (`sentNothing` is `true`);
- an `isError` answer throws the tool's own message and is never decoded as if it were an output;
- an answer that is not the contract's output names the field that disagrees — a missing required field is an
  error, not a default value.

### Fixed: the package builds and is tested on Linux

- `SwiftMCPHTTPClientNIO` and `swift-lsp-mcp` build on Linux.
- The end-to-end HTTP tests run over every client a platform has: NIO on Linux, NIO and Apple on the Mac.
- CI: the pipelines start again. The Linux jobs read the private dependency through a Woodpecker secret, and the Apple
  jobs take a build slot.

## 0.13.0 (2026-12-19): Streamable HTTP server and clients, and sourcekit-lsp as MCP tools

Additive. There is no 0.12.0: its platform work ships here.

### Added: MCP over HTTP

- `SwiftMCPHTTPServer` serves an `MCPServer` over Streamable HTTP on macOS and Linux. Sessions are bounded in count and in
  age, a body past the limit is refused, the default bind is loopback, and a foreign `Origin` is refused.
- A client that reconnects with `Last-Event-ID` gets the events it missed. A session replays its own events only.
- Two clients share one parser and one resume policy: `SwiftMCPHTTPClientApple` (URLSession, every Apple platform) and
  `SwiftMCPHTTPClientNIO` (macOS and Linux).
- `MCPProtocolRevision` names every published protocol revision. The HTTP server serves 2025-03-26, 2025-06-18 and
  2025-11-25, and refuses 2026-07-28 with a 426 that lists what it serves.

### Added: `SwiftLSPMCP`

sourcekit-lsp exposed as MCP tools, on macOS and Linux.

### Changed

- The package builds for iOS, tvOS and visionOS as well as macOS. Starting a process is confined to macOS and Linux.
- shikki-plugin-api 0.31.0 and ShellKit 0.16.0.

### Fixed

- A child process that exits always closes its replies. Its output reader could be freed early, and the caller then waited
  for an end that never came.

## 0.11.0 (2026-12-16): typed arguments, tool lifecycle, and the text of a typed answer

**BREAKING for `TypedMCPTool` only**, a type released in 0.9.0 and used by no published consumer yet. Everything else is additive.

### Changed: a typed tool's arguments are typed, not a `[String: String]`

`TypedMCPTool.Input` is now an `MCPToolInput`: a `Decodable` whose `CodingKeys` conform to `MCPToolArgument`, an enum of
the tool's arguments in which each case carries its own `help`. The shape is shikki-plugin-api's `AbstractArgument`: the
case is the only place an argument's help is written. The schema reads the help from the keys, and `argumentDescriptions`
is deleted. A tool with no argument uses `MCPNoInput`.

- A typed tool's default `doctor()` reports an argument that `CodingKeys` declares and the input never decodes
  (critical), one the input decodes and `CodingKeys` does not declare (critical), and one with no help (warning).

### Changed: a typed answer's text carries the output once, compact

`TypedMCPTool` wrote the text content as the summary plus the output pretty-printed, and attached the same output as
`structuredContent`: the payload twice, the text copy in its most token-expensive form. The text is now the summary and
the output's compact form (`JSONCodec`, sorted keys, no indentation) on one line. `structuredContent` is attached only when
the output is an object, because MCP defines it as an object: a tool whose output is a list or a scalar had its answer
refused by a client that validates it (found when the develop gateway's `chat.search_tools`, a typed tool answering a list,
failed with a schema validation error), and now answers in the text alone.

### Added: `doctor()` and `teardown()` on `MCPTool`

Both default to doing nothing. `doctor()` returns `[DoctorFinding]`, CoreKit's finding type (the one shikki-plugin-api's
`shi doctor` uses; an empty array means the tool passed). `MCPServer.doctor()` collects every tool's findings in
registration order, and a tool whose check throws becomes a critical finding naming it. `teardown()` runs after the server
stops answering, in the reverse order of registration, so a tool releases what it holds (a child process, a folder).

There is no `prepare()`: shikki-plugin-api's command layer has none, and no consumer needs one (a tool that starts a
resource lazily needs no eager start, and a health check is `doctor()`).

- CoreKit floor is now 0.22.0, the release that has `DoctorFinding`. `SwiftMCPCore` does not depend on shikki-plugin-api.

### Added: the text of a typed answer is a renderer's (#27)

A typed tool's answer text is written by an `MCPOutputRendering`, chosen per server
(`MCPServer(outputRenderer:)`) or per tool (`TypedMCPTool.outputRenderer`). `structuredContent` stays the Codable payload.

- `CompactJSONOutput` (the default: the summary and the output on one line) and `SummaryOnlyOutput` (the summary alone,
  for a client known to read `structuredContent`) are in `SwiftMCPCore`.
- `ToonOutput` (`SwiftMCPOutput`) writes the output as TOON through `AgentRenderer`'s one call into toon-swift: a list of
  uniform objects becomes a table with its columns named once.
- A renderer that throws falls back to compact JSON and logs a warning; the call is not lost.

### Fixed: the child-process tests wait up to 30 s (#28)

`MCPChildProcessTests` waited 5 s for a process to start and report closed and failed on a loaded machine (red, red,
green, green on one commit). The four waits share one 30 s deadline; a deadline that is not reached costs nothing.

## 0.10.0 (2026-12-16): one codec, CoreKit's, and the AI/MCP renderer

### BREAKING: one codec, CoreKit's

**BREAKING.** `JSONEncoder.mcp`, `JSONEncoder.mcpPretty`, `JSONEncoder.mcpConfig` and `JSONDecoder.mcp` are deleted, with
the file that declared them. Every encode and decode in the SDK goes through CoreKit's `JSONCodec`. No typealias and no
shim: no consumer in the fleet used these extensions (ShikkiMCP, shikki-chat-mcp, AIKit and shikki: zero uses).

- `JSONEncoder.mcp` and `JSONDecoder.mcp` become `JSONCodec()` (the `standard` flavour), `mcpPretty` becomes
  `JSONCodec(flavour: .humanReadable)`, and `mcpConfig` becomes `JSONCodec(flavour: .pretty)`.
- `MCPClientConfig.encoder` and `MCPClientConfig.decoder` become one `MCPClientConfig.codec`. ShikkiMCP's contract test
  is the one fleet consumer of the old pair (two lines); it moves to `codec.encode` and `codec.decode` when it bumps.
- No wire type carries a `Date`, so the fleet codec's ISO 8601 dates change no byte on the wire.
- A source ratchet, `JSONSingleSourceRatchetTests`, fails when a source declares its own JSON value enum or extends
  `JSONEncoder` or `JSONDecoder` with a configuration of its own.
- CoreKit floor is now 0.21.0, the release that has the `humanReadable` flavour.

### Added: `SwiftMCPOutput`, the AI/MCP renderer, and `structuredContent`

`SwiftMCPOutput` is a new library beside `SwiftMCPServer`. Its `AgentRenderer` conforms to
shikki-plugin-api's `OutputRenderer` and writes an `OutputDocument` as TOON text beside a
`structuredContent` payload, so a plugin emits ONE typed answer and the host picks the renderer.

TOON is wave 1's measured verdict (spec 89ecd4a1: equal task success to JSON, 19% fewer payload tokens,
lossless on every list of the corpus). The text comes from the official `toon-format/toon-swift` package
(`from: "0.5.2"`) — **no TOON encoder or decoder is written here**. Conformance is proven against that
package's own fixture corpus, read from the resolved checkout rather than from a copy: all 179 encode cases
of toon-format/spec v4.1.1 go through `AgentRenderer.encode`, and wave 1's four recorded lists come out
byte-identical (plans 2569, backlog 4241, specs 4316, mixed 3819 bytes).

A lone list renders as the bare root table (`[30]{id,title,…}:`); a document with a page, a message, a
titled section or a second list renders as an object with `items` and `page`, the page envelope the output
contract already specifies.

`ToolResultBuilder.success(_:structuredContent:)` and `.error(_:structuredContent:)` (in `SwiftMCPServer`)
build a `tools/call` result that carries both the text block and the machine-readable value, and
`JSONValue.structuredContent` reads it back through the same key. The payload survives a strict call's
`DispositionReport`.

SwiftMCP now depends on shikki-plugin-api from 0.27.0 and toon-swift from 0.5.2.

## 0.9.0 (2026-12-16): typed tools

**Additive**: nothing public was removed or changed, which is why this is a minor.

### Added: `TypedMCPTool`, a tool declared by its models

A tool declares an `Input` and an `Output` (`Codable`) and one `run`. The input schema is derived from `Input`
(`ToolSchemaProbe`: a non-optional property is required, an optional one is not, a `CaseIterable` string enum lists its
cases, nested models, arrays, dictionaries and any-JSON fields are typed), a call is held to it before the tool runs (an
unknown, missing, wrong-type or out-of-enum argument is refused with a disposition naming the reason), and the answer
carries the output as `structuredContent` beside the text, with the call's disposition in `_meta`. There is no second
description of the models to keep in step.

- `argumentDescriptions` (by argument name) is merged into the derived schema as each property's `description`; an
  argument it does not name stays bare.
- A model with a hand-written `init(from:)` that reads sequences or nested containers directly is typed only as far as it
  reads by type; such a tool can declare `inputSchema` itself, since the derived one is only a default.

## 0.8.0 (2026-12-15): one `JSONValue`, CoreKit's

**BREAKING.** `SwiftMCPCore.JSONValue` is deleted; every API that took or returned it now uses `CoreKit.JSONValue`. No typealias: a second name would be a second vocabulary, and the duplicate made `import CoreKit` ambiguous in every consumer.

- Import it with `import enum CoreKit.JSONValue` (a bare `import CoreKit` is fine where no other module declares one).
- `.int(Int)` becomes `.integer(Int64)`; literals work too (`let n: JSONValue = 42`).
- `JSONValue.from(_ any:)` becomes `JSONValue(untyped:)` (also maps `NSNull` and `NSNumber`).
- `intValue` and `doubleValue` also accept an exactly-representable number of the other kind.
- CoreKit floor is now 0.19.0 (the accessors).
- Also in this release: ShellKit 0.14.0 (#18).

## 0.7.0 (2026-12-11): an HTTP client, strict calls, and server instructions

**Additive**: nothing public was removed, which is why this is a minor.

### Added: `MCPHTTPToolClient`, an `MCPToolClient` over HTTP, built on NetKit (#13)

`MCPHTTPToolClient` (in `SwiftMCPClient`) is the consumer side for a server reached over HTTP:
`GET /tools/list` and `POST /tools/call`, with typed Codable DTOs. It is built on NetKit's
`TypedNetworkClient`, so the transport is NetKit's injected `HTTPTransport` (a live `URLSession` by
default, a stub in tests) and the client holds no raw request code. `MCPServerLocation` validates the
address and keeps a mount path. SwiftMCP now depends on NetKit from 3.3.0.

### Added: opt-in strict calls and `initialize` instructions on `MCPServer` (#15)

`MCPServer(..., instructions:)` is sent on `initialize`. `MCPServer(..., callPolicy: .strict)` refuses an
unknown tool, an unknown / missing / mistyped argument or an out-of-`enum` value before the handler runs,
with a "did you mean", and every result carries a disposition (`satisfied`, `refused`, `transient`,
`indeterminate`) as a last content block and in `_meta."mcp/disposition"`. A server that changes nothing
behaves as before. `ToolArgumentCheck` is the checker shikki-chat-mcp can now drop its copy of.

### Changed

- `MCPHTTPClientError.httpStatus` carries only the status: NetKit's status error keeps no response body.

## 0.6.0 (2026-12-10): the consumer side of an MCP server

**Additive**: nothing public was removed, which is why this is a minor.

### Added: `MCPToolClient` and `NoopMCPToolClient` in `SwiftMCPCore` (#10)

`MCPToolClient` is one MCP server as a consumer sees it: `id`, `listTools() -> [MCPToolDescriptor]`, `describe(tool:) -> MCPToolDescriptor?` (by default a search of the list) and `call(tool:arguments:) -> JSONValue`. A consumer such as a tool loop takes any `MCPToolClient` by injection and names no transport; the live stdio client stays in `SwiftMCPClient`. `NoopMCPToolClient` exports nothing and refuses a call by name (`MCPToolClientError.noSuchTool`) instead of succeeding. `SwiftMCPCore` carries 6 more tests (34).

### Changed

- Fleet lint rules and the 0.4.0 comment rule, with 108 existing findings baselined (#8, #9).
