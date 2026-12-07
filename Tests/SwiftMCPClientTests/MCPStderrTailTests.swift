import Foundation
import Testing
@testable import SwiftMCPClient

@Suite("MCPStderr — what a chunk of child stderr means, and the capped tail")
struct MCPStderrTailTests {

    @Test("an empty chunk is end of stream")
    func emptyChunkStops() {
        #expect(MCPStderr.action(for: Data()) == .stop)
    }

    @Test("bytes that are not UTF-8 are discarded, not recorded")
    func invalidUTF8IsDiscarded() {
        #expect(MCPStderr.action(for: Data([0xFF, 0xFE, 0xFD])) == .discard)
    }

    @Test("text is appended verbatim")
    func textIsAppended() {
        #expect(MCPStderr.action(for: Data("boom\n".utf8)) == .append("boom\n"))
    }

    @Test("the tail is capped at 4096 bytes and keeps the END of the output")
    func tailKeepsTheEnd() {
        #expect(MCPStderr.tailMaxBytes == 4096)
        let noisy = String(repeating: "a", count: 10_000) + "THE-REAL-ERROR"

        let tail = MCPStderr.trimmedTail(noisy)

        #expect(tail.utf8.count <= MCPStderr.tailMaxBytes)
        #expect(tail.hasSuffix("THE-REAL-ERROR"))
    }

    @Test("a short tail is returned untouched")
    func shortTailIsUntouched() {
        #expect(MCPStderr.trimmedTail("short") == "short")
    }
}
