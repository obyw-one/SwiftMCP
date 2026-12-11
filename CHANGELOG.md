# Changelog

## 0.6.0 (2026-12-10): the consumer side of an MCP server

**Additive**: nothing public was removed, which is why this is a minor.

### Added: `MCPToolClient` and `NoopMCPToolClient` in `SwiftMCPCore` (#10)

`MCPToolClient` is one MCP server as a consumer sees it: `id`, `listTools() -> [MCPToolDescriptor]`, `describe(tool:) -> MCPToolDescriptor?` (by default a search of the list) and `call(tool:arguments:) -> JSONValue`. A consumer such as a tool loop takes any `MCPToolClient` by injection and names no transport; the live stdio client stays in `SwiftMCPClient`. `NoopMCPToolClient` exports nothing and refuses a call by name (`MCPToolClientError.noSuchTool`) instead of succeeding. `SwiftMCPCore` carries 6 more tests (34).

### Changed

- Fleet lint rules and the 0.4.0 comment rule, with 108 existing findings baselined (#8, #9).
