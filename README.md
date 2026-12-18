# shikki-lsp-mcp

The Swift language server as MCP tools: `lsp_hover`, `lsp_definition`, `lsp_references`, `lsp_diagnostics`.

Two things come out of this package:

- **`ShikkiLSPMCP`**, a library. `SourceKitLSPClient` is the `sourcekit-lsp` client (every reply goes through `LSPSanitizer`, so a diagnostic cannot carry an escape sequence or an injected instruction into a prompt), `MetsukeDiagnostic` and the location types are its vocabulary, and `LSPTools.all(client:projectRoot:)` returns the four tools as `[any MCPTool]` over any `LSPClientProtocol`. A host wraps them in its own transport: shikki wraps them in AIKit's in-process client for its tool loop.
- **`shikki-lsp-mcp`**, a stdio MCP server over the same tools, for any MCP host that is not shikki:

  ```
  shikki-lsp-mcp [--project-root <path>] [--sourcekit-lsp <path>]
  ```

  The language server is booted lazily on the first call, for the project root (the working directory when none is given).

## Boundaries

The package depends on SwiftMCP (the tool vocabulary and the stdio server), ShellKit (the subprocess seam) and CoreKit. It knows nothing of shikki's kernel, AIKit or any app; a host's grants, journal and seat limits stay the host's.

## Testing

`kagami test --scope ShikkiLSPMCP`.
