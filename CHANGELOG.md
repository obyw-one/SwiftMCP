# Changelog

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
