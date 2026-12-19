import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

// MARK: - TestPathsTests

/// The fixture tree is held to the same checks as any other ``VirtualNodeNaming`` enum in the fleet.
///
/// Review thread on #32 asked for the node tree instead of hand-made paths. The point of the tree is that it
/// can be CHECKED — a parent cycle, two cases naming one node, or a node escaping its root are all reported
/// rather than discovered when a fixture lands somewhere surprising. Asserting that here is what makes the
/// change worth more than a different spelling of the same strings.
@Suite("the suite's fixture tree is a declared tree, resolved under a run-scoped root")
struct TestPathsTests {

    @Test("the tree is sound: no cycle, no collision, nothing escaping the root")
    func treeIsSound() {
        let violations = VirtualNodeNamingRatchet.violations(of: LSPTestTree.self, in: TestPaths.layer)
        #expect(violations.isEmpty, "\(violations)")
    }

    @Test("every fixture path is contained in the run root")
    func everythingIsContainedInTheRunRoot() {
        let root = TestPaths.runRoot.url
        for node in LSPTestTree.allCases {
            #expect(
                PathContainment.isContained(TestPaths.layer.base(of: node), in: root),
                "\(node) escaped \(root.path)")
        }
    }

    /// The old version put fixtures straight in the host's shared temporary directory, so two runs of this
    /// target on one machine wrote to the same place.
    @Test("the run root is scoped to this run, not to the shared temporary directory")
    func runRootIsNotTheSharedTemporaryDirectory() {
        let shared = FileManager.default.temporaryDirectory.path(percentEncoded: false)
        let run = TestPaths.runRoot.url.path(percentEncoded: false)
        #expect(run != shared)
        #expect(run.hasPrefix(shared))
        #expect(run.contains(".tests"))
        #expect(run.hasSuffix("SwiftLSPMCPTests") || run.hasSuffix("SwiftLSPMCPTests/"))
    }

    @Test("a nested node resolves under its declared parent")
    func nestedNodeSitsUnderItsParent() {
        #expect(TestPaths.directory(.sources).hasPrefix(TestPaths.directory(.projectRoot)))
        #expect(TestPaths.directory(.project).hasPrefix(TestPaths.directory(.projectRoot)))
    }

    @Test("a file resolves inside the node it names")
    func fileSitsInsideItsNode() {
        #expect(TestPaths.file("a.swift").hasPrefix(TestPaths.projectRoot))
        #expect(TestPaths.file("a.swift", in: .sources).hasPrefix(TestPaths.directory(.sources)))
    }

    /// `outsideSandbox` has to be outside by construction; a test that asserted on `/etc/passwd` was really
    /// asserting that the host is a Unix.
    @Test("the out-of-sandbox path really is outside the run root")
    func outsideSandboxIsOutside() {
        #expect(!TestPaths.outsideSandbox.hasPrefix(TestPaths.runRoot.url.path(percentEncoded: false)))
        #expect(!TestPaths.outsideSandbox.contains("passwd"))
    }
}
