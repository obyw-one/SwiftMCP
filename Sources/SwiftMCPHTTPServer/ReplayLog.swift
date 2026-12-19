import Foundation

/// One event the server sent on a stream, kept so a reconnecting client can ask for what it missed.
public struct ReplayableEvent: Sendable, Equatable {
    public let id: Int
    /// The session the event was sent to: the only one that may read it back.
    public let session: SessionID
    public let payload: Data
    public let sentAt: Date

    public init(id: Int, session: SessionID, payload: Data, sentAt: Date) {
        self.id = id
        self.session = session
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
    public func append(_ payload: Data, to session: SessionID, now: Date = Date()) -> ReplayableEvent {
        trim(now: now)
        let event = ReplayableEvent(id: nextID, session: session, payload: payload, sentAt: now)
        nextID += 1
        events.append(event)
        if events.count > capacity { events.removeFirst(events.count - capacity) }
        return event
    }

    /// The events `session` was sent after `lastEventID`, never another session's. A client that asks for an id the log has dropped gets nil, which the
    /// transport turns into "start a fresh stream" rather than a silent gap.
    public func events(for session: SessionID, after lastEventID: Int?, now: Date = Date()) -> [ReplayableEvent]? {
        trim(now: now)
        let own = events.filter { $0.session == session }
        guard let lastEventID else { return own }
        if let oldest = events.first?.id, lastEventID < oldest - 1 { return nil }
        return own.filter { $0.id > lastEventID }
    }

    public var count: Int { events.count }

    private func trim(now: Date) {
        events.removeAll { now.timeIntervalSince($0.sentAt) > window }
    }
}
