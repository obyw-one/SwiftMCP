import Foundation
import Testing
@testable import SwiftMCPClient

@Suite("MCPLineMailbox — newline-delimited replies awaited one at a time")
struct MCPLineMailboxTests {

    @Test("a chunk split across feeds is delivered as one line")
    func splitChunkIsOneLine() async {
        let mailbox = MCPLineMailbox()
        mailbox.feed(Data("{\"id\":".utf8))
        mailbox.feed(Data("1}\nsecond\n".utf8))

        #expect(await mailbox.next(within: .seconds(2)) == .line(Data("{\"id\":1}".utf8)))
        #expect(await mailbox.next(within: .seconds(2)) == .line(Data("second".utf8)))
    }

    @Test("a waiter parked before the data arrives is resumed by the feed")
    func parkedWaiterIsResumed() async {
        let mailbox = MCPLineMailbox()
        async let reply = mailbox.next(within: .seconds(5))
        try? await Task.sleep(nanoseconds: 100_000_000)
        mailbox.feed(Data("late\n".utf8))

        #expect(await reply == .line(Data("late".utf8)))
    }

    @Test("with nothing to read, next times out")
    func emptyMailboxTimesOut() async {
        let mailbox = MCPLineMailbox()

        #expect(await mailbox.next(within: .milliseconds(100)) == .timedOut)
    }

    @Test("close flushes an unterminated tail, then reports closed")
    func closeFlushesTheTail() async {
        let mailbox = MCPLineMailbox()
        mailbox.feed(Data("tail-without-newline".utf8))
        mailbox.close()

        #expect(await mailbox.next(within: .seconds(2)) == .line(Data("tail-without-newline".utf8)))
        #expect(await mailbox.next(within: .seconds(2)) == .closed)
    }
}
