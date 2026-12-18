import CoreKit
import Foundation

/// Paths a test needs, composed from components under the scratch root — no literal holds a separator.
enum TestPaths {
    /// The fleet codec, so a round-trip test measures the coder the package itself uses.
    static let codec: any JSONCoding = JSONCodec()

    /// The scratch directory these suites pretend is a project root.
    static let projectRoot = directory("shikki-lsp-mcp-tests")

    /// A directory under the scratch root.
    static func directory(_ name: String) -> String {
        FileManager.default.temporaryDirectory
            .appending(path: name, directoryHint: .isDirectory)
            .path(percentEncoded: false)
    }

    /// A file under the scratch root.
    static func file(_ name: String) -> String {
        FileManager.default.temporaryDirectory
            .appending(path: name, directoryHint: .notDirectory)
            .path(percentEncoded: false)
    }

    /// A path a sandbox check must refuse: the system password file, named by components.
    static let outsideSandbox = URL(filePath: NSOpenStepRootDirectory(), directoryHint: .isDirectory)
        .appending(path: "etc", directoryHint: .isDirectory)
        .appending(path: "passwd", directoryHint: .notDirectory)
        .path(percentEncoded: false)
}
