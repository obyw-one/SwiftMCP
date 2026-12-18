import Foundation
import ShikkiLSPMCP
import SwiftMCPCore
import SwiftMCPServer

/// The language server as a stdio MCP server: `shikki-lsp-mcp [--project-root <path>] [--sourcekit-lsp <path>]`.
@main
struct ShikkiLSPMCPMain {
    private static let binaryVersion = "0.1.0"
    private static let projectRootFlag = "--project-root"
    private static let sourceKitFlag = "--sourcekit-lsp"

    static func main() async {
        let arguments = CommandLine.arguments
        let projectRoot = value(of: projectRootFlag, in: arguments) ?? FileManager.default.currentDirectoryPath
        let client: SourceKitLSPClient
        if let path = value(of: sourceKitFlag, in: arguments) {
            client = SourceKitLSPClient(lspPath: path)
        } else {
            client = SourceKitLSPClient()
        }
        let server = MCPServer(name: LSPTools.serverID, version: binaryVersion)
        do {
            try await server.register(LSPTools.all(client: client, projectRoot: projectRoot))
        } catch {
            FileHandle.standardError.write(Data("shikki-lsp-mcp: failed to register tools: \(error)\n".utf8))
            exit(1)
        }
        await server.run(transport: .stdio)
    }

    private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
