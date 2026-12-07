import CoreKit
import Foundation

/// Newline-delimited replies from a child, awaited one at a time.
public final class MCPLineMailbox: Sendable {

    /// What one wait yields.
    public enum Reply: Sendable, Equatable {
        case line(Data)
        case closed
        case timedOut
    }

    private struct Waiter: Sendable {
        let id: UUID
        let continuation: CheckedContinuation<Reply, Never>
    }

    private struct State: Sendable {
        var pending = Data()
        var lines: [Data] = []
        var isClosed = false
        var waiter: Waiter?
    }

    private let state = LockedState(State())

    public init() {}

    /// Appends a chunk of the child's stdout and releases any complete lines.
    public func feed(_ chunk: Data) {
        deliver { state in
            state.pending.append(chunk)
            while let newline = state.pending.firstIndex(of: UInt8(ascii: "\n")) {
                state.lines.append(Data(state.pending[state.pending.startIndex..<newline]))
                state.pending = Data(state.pending[state.pending.index(after: newline)...])
            }
        }
    }

    /// Marks end of output, flushing an unterminated last line.
    public func close() {
        deliver { state in
            if !state.pending.isEmpty {
                state.lines.append(state.pending)
                state.pending = Data()
            }
            state.isClosed = true
        }
    }

    /// The next line, `.closed` at end of output, or `.timedOut` after `limit`.
    public func next(within limit: Duration) async -> Reply {
        let id = UUID()
        let timer = Task { [weak self] in
            try await TaskDeadline.sleep(limit)
            self?.expire(id)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                deliver { $0.waiter = Waiter(id: id, continuation: continuation) }
                if Task.isCancelled { expire(id) }
            }
        } onCancel: {
            expire(id)
        }
    }

    private func expire(_ id: UUID) {
        let waiter: Waiter? = state.withLock { state in
            guard state.waiter?.id == id else { return nil }
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.continuation.resume(returning: .timedOut)
    }

    private func deliver(_ change: @Sendable (inout State) -> Void) {
        let ready: (Waiter, Reply)? = state.withLock { state in
            change(&state)
            guard let waiter = state.waiter else { return nil }
            let reply: Reply
            if !state.lines.isEmpty {
                reply = .line(state.lines.removeFirst())
            } else if state.isClosed {
                reply = .closed
            } else {
                return nil
            }
            state.waiter = nil
            return (waiter, reply)
        }
        if let (waiter, reply) = ready { waiter.continuation.resume(returning: reply) }
    }
}
