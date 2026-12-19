// WHY: it covers MCPChildProcess, which exists on macOS and Linux only.
#if os(macOS) || os(Linux)

import enum CoreKit.PathSeparator
import Foundation
import Logging
import Testing
@testable import SwiftMCPClient

@Suite("MCPChildProcess — an MCP server as a child over pipes")
struct MCPChildProcessTests {
    /// A process that is started and read under a loaded machine can take seconds; a deadline costs nothing when it is not reached.
    private static let deadline = Duration.seconds(30)

    private let logger = Logger(label: "swiftmcp.client.tests")

    private enum HostBinary {
        static let cat = binary("cat")
        static let sh = binary("sh")

        private static func binary(_ name: String) -> String {
            URL(filePath: PathSeparator.posix.rawValue, directoryHint: .isDirectory).appending(components: "bin", name).path
        }
    }

    @Test("what is written to the child's stdin comes back as a reply line")
    func childEchoesALine() async throws {
        let child = try await MCPChildProcess.launch(path: HostBinary.cat, label: "cat", logger: logger)
        defer { child.stop() }

        try child.write(Data("hello\n".utf8))

        #expect(await child.replies.next(within: Self.deadline) == .line(Data("hello".utf8)))
        #expect(child.pid > 0)
        #expect(child.isRunning)
    }

    @Test("stop ends a cat child, which then reports an exit code")
    func stopEndsTheChild() async throws {
        let child = try await MCPChildProcess.launch(path: HostBinary.cat, label: "cat", logger: logger)

        child.stop()

        let code = await child.exitCode(within: Self.deadline)
        #expect(code != nil)
        #expect(child.isRunning == false)
        #expect(child.exitCodeIfExited == code)
    }

    @Test("a child that exits non-zero reports its code and its stderr tail")
    func nonZeroExitIsReported() async throws {
        let child = try await MCPChildProcess.launch(
            path: HostBinary.sh, arguments: ["-c", "echo diagnosis >&2; exit 7"], label: "sh", logger: logger)

        #expect(await child.exitCode(within: Self.deadline) == 7)
        #expect(await child.replies.next(within: Self.deadline) == .closed)
        #expect(child.stderrTail.contains("diagnosis"))
    }

    @Test("every child that exits closes its replies, however late the reader is served")
    func everyExitClosesTheReplies() async throws {
        for _ in 0..<40 {
            let child = try await MCPChildProcess.launch(
                path: HostBinary.sh, arguments: ["-c", "echo last"], label: "sh", logger: logger)
            #expect(await child.exitCode(within: Self.deadline) == 0)
            #expect(await child.replies.next(within: Self.deadline) == .line(Data("last".utf8)))
            #expect(await child.replies.next(within: Self.deadline) == .closed)
        }
    }

    @Test("a child still running after the limit reports nil, not a made-up code")
    func runningChildHasNoExitCode() async throws {
        let child = try await MCPChildProcess.launch(
            path: HostBinary.sh, arguments: ["-c", "sleep 30"], label: "sh", logger: logger)
        defer { child.stop() }

        #expect(await child.exitCode(within: .milliseconds(200)) == nil)
    }

    @Test("a path that cannot be launched throws instead of returning a dead child")
    func missingBinaryThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await MCPChildProcess.launch(path: HostBinary.cat + "-absent", label: "x", logger: logger)
        }
    }
}

#endif
