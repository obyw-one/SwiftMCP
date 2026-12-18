import Foundation

/// One event the server sent on a stream, kept so a reconnecting client can ask for what it missed.
public struct ReplayableEvent: Sendable, Equatable {
    public let id: Int
    public let payload: Data
    public let sentAt: Date

    public init(id: Int, payload: Data, sentAt: Date) {
        self.id = id
        self.payload = payload
        self.sentAt = sentAt
    }
}

/// The replay log behind `Last-Event-ID`.
///
/// Bounded twice, in count and in age, for the same reason as the session table. The age bound is the one that
/// matters for correctness: it must outlive the client's back-off ceiling, or a client that waits the maximum
/// before reconnecting is told to start over precisely when it was being most polite.
public actor ReplayLog {
    public let capacity: Int
    public let window: TimeInterval

    private var events: [ReplayableEvent] = []
    private var nextID = 1

    public init(capacity: Int = 1024, window: TimeInterval = 300) {
        self.capacity = capacity
        self.window = window
    }

    /// Whether this log can still serve a client that reconnects after waiting `ceiling`.
    nonisolated public func outlives(backoffCeiling: TimeInterval) -> Bool { window > backoffCeiling }

    @discardableResult
    public func append(_ payload: Data, now: Date = Date()) -> ReplayableEvent {
        trim(now: now)
        let event = ReplayableEvent(id: nextID, payload: payload, sentAt: now)
        nextID += 1
        events.append(event)
        if events.count > capacity { events.removeFirst(events.count - capacity) }
        return event
    }

    /// The events after `lastEventID`. A client that asks for an id the log has dropped gets nil, which the
    /// transport turns into "start a fresh stream" rather than a silent gap.
    public func events(after lastEventID: Int?, now: Date = Date()) -> [ReplayableEvent]? {
        trim(now: now)
        guard let lastEventID else { return events }
        if let oldest = events.first?.id, lastEventID < oldest - 1 { return nil }
        return events.filter { $0.id > lastEventID }
    }

    public var count: Int { events.count }

    private func trim(now: Date) {
        events.removeAll { now.timeIntervalSince($0.sentAt) > window }
    }
}
