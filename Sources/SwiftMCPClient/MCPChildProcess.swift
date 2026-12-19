// WHY: iOS, tvOS and visionOS have no process API, so this file compiles on macOS and Linux only.
#if os(macOS) || os(Linux)

import CoreKit
import Foundation
import Logging
import ShellKit

/// An MCP server child over pipes, run by ShellKit `TerminalProcess`; every wait suspends.
public final class MCPChildProcess: Sendable {
    private struct State: Sendable {
        var exitCode: Int32?
        public var stderrTail = ""
    }

    public let pid: Int32
    public let replies: MCPLineMailbox
    private let stdinWriter: FileHandle
    /// Held until this child is released: a reader freed earlier takes the end-of-output event with it.
    private let stdoutReader: FileHandle
    private let stderrReader: FileHandle
    private let stopRequest: ProcessStopRequest
    private let completion: Task<Int32?, Never>
    private let state: LockedStateBox<State>
    private let logger: Logger
    private let label: String

    public var isRunning: Bool { state.value.withLock { $0.exitCode == nil } }
    public var exitCodeIfExited: Int32? { state.value.withLock { $0.exitCode } }
    public var stderrTail: String { state.value.withLock { $0.stderrTail } }

    private init(
        pid: Int32,
        replies: MCPLineMailbox,
        stdinWriter: FileHandle,
        stdoutReader: FileHandle,
        stderrReader: FileHandle,
        stopRequest: ProcessStopRequest,
        completion: Task<Int32?, Never>,
        state: LockedStateBox<State>,
        logger: Logger,
        label: String
    ) {
        self.pid = pid
        self.replies = replies
        self.stdinWriter = stdinWriter
        self.stdoutReader = stdoutReader
        self.stderrReader = stderrReader
        self.stopRequest = stopRequest
        self.completion = completion
        self.state = state
        self.logger = logger
        self.label = label
    }

    deinit { stop() }

    /// Starts `path` with `arguments` and returns once its pid is known; `label` names it in logs.
    public static func launch(
        path: String, arguments: [String] = [], label: String, logger: Logger
    ) async throws -> MCPChildProcess {
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        let replies = MCPLineMailbox()
        let state = LockedStateBox(State())
        let stopRequest = ProcessStopRequest()

        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                replies.close()
            } else {
                replies.feed(data)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            switch MCPStderr.action(for: handle.availableData) {
            case .stop:
                handle.readabilityHandler = nil
            case .append(let line):
                logger.debug(
                    "\(label) stderr: \(line.trimmingCharacters(in: .whitespacesAndNewlines))")
                state.value.withLock { $0.stderrTail = MCPStderr.trimmedTail($0.stderrTail + line) }
            case .discard:
                break
            }
        }

        let (spawned, spawn) = AsyncStream.makeStream(of: Result<Int32, Error>.self)
        let completion = Task.detached { () -> Int32? in
            do {
                let result = try await TerminalProcess.run(
                    [path] + arguments,
                    attachment: .handles(
                        stdin: stdin.fileHandleForReading,
                        stdout: stdout.fileHandleForWriting,
                        stderr: stderr.fileHandleForWriting),
                    forwardedSignals: [],
                    stop: stopRequest,
                    onSpawn: { pid in
                        Self.close(stdin.fileHandleForReading, label: label, logger: logger)
                        Self.close(stdout.fileHandleForWriting, label: label, logger: logger)
                        Self.close(stderr.fileHandleForWriting, label: label, logger: logger)
                        spawn.yield(.success(pid))
                        spawn.finish()
                    }
                )
                state.value.withLock { $0.exitCode = result.exitCode }
                return result.exitCode
            } catch {
                spawn.yield(.failure(error))
                spawn.finish()
                return nil
            }
        }

        var iterator = spawned.makeAsyncIterator()
        guard let outcome = await iterator.next() else {
            throw ShellError.launchFailed(args: [path], underlying: "the launch reported no pid")
        }
        return MCPChildProcess(
            pid: try outcome.get(),
            replies: replies,
            stdinWriter: stdin.fileHandleForWriting,
            stdoutReader: stdout.fileHandleForReading,
            stderrReader: stderr.fileHandleForReading,
            stopRequest: stopRequest,
            completion: completion,
            state: state,
            logger: logger,
            label: label
        )
    }

    /// Writes to the child's stdin; a closed pipe throws instead of raising SIGPIPE.
    public func write(_ data: Data) throws {
        Self.suppressSIGPIPE(on: stdinWriter)
        try stdinWriter.write(contentsOf: data)
    }

    /// The exit status, or nil if the child is still running after `limit`.
    public func exitCode(within limit: Duration) async -> Int32? {
        if let code = exitCodeIfExited { return code }
        let completion = completion
        let race = ExitRace()
        return await withCheckedContinuation { continuation in
            race.arm(continuation)
            Task.detached { race.settle(await completion.value) }
            Task.detached {
                try? await TaskDeadline.sleep(limit)
                race.settle(nil)
            }
        }
    }

    /// Closes the child's stdin and asks it to end. Returns without waiting.
    public func stop() {
        stderrReader.readabilityHandler = nil
        Self.close(stdinWriter, label: label, logger: logger)
        stopRequest.stop()
    }

    private static func close(_ handle: FileHandle, label: String, logger: Logger) {
        do {
            try handle.close()
        } catch {
            logger.warning("\(label) pipe end not closed, its descriptor leaks: \(error)")
        }
    }

    private static func suppressSIGPIPE(on handle: FileHandle) {
        #if canImport(Darwin)
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
    }
}

/// Resolves one waiter exactly once, whichever of the exit or the deadline arrives first.
private final class ExitRace: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<Int32?, Never>?
        var outcome: Int32??
    }

    private let state = LockedState(State())

    func arm(_ continuation: CheckedContinuation<Int32?, Never>) {
        let ready: Int32?? = state.withLock { current in
            if let outcome = current.outcome { return outcome }
            current.continuation = continuation
            return nil
        }
        if let ready { continuation.resume(returning: ready) }
    }

    func settle(_ value: Int32?) {
        let waiter: CheckedContinuation<Int32?, Never>? = state.withLock { current in
            guard current.outcome == nil else { return nil }
            current.outcome = .some(value)
            defer { current.continuation = nil }
            return current.continuation
        }
        waiter?.resume(returning: value)
    }
}

/// Shares one `LockedState` between the child and the callbacks that outlive the call that created it.
final class LockedStateBox<Value: Sendable>: Sendable {
    let value: LockedState<Value>

    init(_ initial: Value) {
        value = LockedState(initial)
    }
}

#endif
