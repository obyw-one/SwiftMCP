import CoreKit
import Foundation

// MARK: - LSPTestEnvKey

/// The environment variables the fixture root is keyed on. A name is a case here, never a literal at a call
/// site — the same rule the sources are held to.
enum LSPTestEnvKey: String, EnvKeyProviding, CaseIterable, Sendable {
    /// The branch CI is building, used only as a readable grouping segment.
    case branch = "CI_COMMIT_BRANCH"
    /// The dispatch correlation id, which is what makes a run's subtree unique.
    case correlationID = "SHIKKI_CORRELATION_ID"
}

// MARK: - LSPTestTree

/// The nodes this suite's fixtures live on, declared the way `ShikkiTree` declares shikki's.
///
/// A raw value is ONE segment and a nested node names its parent by CASE, so the compiler checks the parent
/// exists and renaming a node moves its children with it. Nothing here spells a separator and nothing here
/// spells a root: where the tree LANDS is the injected root of ``TestPaths/layer``, not a property of these
/// names. Because the enum is `CaseIterable` and every case states its parent, the hierarchy is derived
/// rather than hand-kept, which is what lets `VirtualNodeNamingRatchet` check it.
enum LSPTestTree: String, VirtualNodeNaming, Sendable {
    /// `swift-lsp-mcp-tests` — the directory these suites treat as a project root.
    case projectRoot = "swift-lsp-mcp-tests"
    /// `swift-lsp-mcp-tests/project` — a second root, for the suites that initialize a client twice.
    case project
    /// `swift-lsp-mcp-tests/sources` — fixture sources a suite writes and reads back.
    case sources

    var parent: LSPTestTree? { self == .projectRoot ? nil : .projectRoot }
}

// MARK: - TestPaths

/// Paths a test needs, resolved through CoreKit's path layer: no literal holds a separator, and no literal
/// holds a root.
///
/// Review thread on #32: this composed `FileManager.default.temporaryDirectory` with `appending(path:)` by
/// hand, which is the shape the fleet's node tree replaced. A hand-made path cannot be checked for a
/// collision or for escaping its root, and it names the host's SHARED temporary directory, where two runs of
/// one target land in one directory and race. ``TestRunRoot`` gives each run its own subtree and ``PathLayer``
/// resolves every declared node under it.
enum TestPaths {

    /// The fleet codec, so a round-trip test measures the coder the package itself uses.
    static let codec: any JSONCoding = JSONCodec()

    /// The run-scoped root: `<temp>/.tests/<branch>/<correlation-id>/SwiftLSPMCPTests/`.
    ///
    /// The correlation id comes from the dispatch environment when there is one and is otherwise this
    /// process's id, so two suites running at once never share a directory.
    static let runRoot: TestRunRoot = {
        let environment = ProcessInfo.processInfo.environment
        do {
            return try TestRunRoot(
                base: FileManager.default.temporaryDirectory,
                branch: environment[LSPTestEnvKey.branch.rawValue] ?? "local",
                correlationID: environment[LSPTestEnvKey.correlationID.rawValue]
                    ?? String(ProcessInfo.processInfo.processIdentifier),
                target: "SwiftLSPMCPTests")
        } catch {
            preconditionFailure("the test run root is built from literals and a pid, so it cannot fail: \(error)")
        }
    }()

    /// The layer every fixture path is resolved through.
    static let layer: PathLayer = {
        do {
            return try PathLayer(root: runRoot.url)
        } catch {
            preconditionFailure("the run root is an absolute file URL by construction: \(error)")
        }
    }()

    /// The scratch directory these suites pretend is a project root.
    static var projectRoot: String { directory(.projectRoot) }

    /// A declared directory's path under the run root.
    static func directory(_ node: LSPTestTree) -> String {
        layer.base(of: node).path(percentEncoded: false)
    }

    /// A file inside a declared directory.
    static func file(_ name: String, in node: LSPTestTree = .projectRoot) -> String {
        layer.base(of: node)
            .appending(path: name, directoryHint: .notDirectory)
            .path(percentEncoded: false)
    }

    /// A path a sandbox check must refuse: outside the run root by construction rather than by spelling.
    ///
    /// It used to be `/etc/passwd`, which made the assertion depend on the host having one — Windows does
    /// not, and the suite is meant to run wherever the package does.
    static let outsideSandbox = runRoot.base
        .appending(path: "outside-every-sandbox", directoryHint: .isDirectory)
        .path(percentEncoded: false)
}
