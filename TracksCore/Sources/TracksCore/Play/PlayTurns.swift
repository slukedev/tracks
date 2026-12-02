import Foundation
import Observation

/// Which play request is the newest, so a slow one can't land over a newer one.
///
/// A request takes its turn before anything that waits (a music service's lookup, the chosen
/// speaker), and each wait comes back only while its turn is still the newest. Pause while a
/// request is still getting ready ends its turn, so it doesn't start after all.
@MainActor
@Observable
public final class PlayTurns {
    /// The newest turn taken.
    @ObservationIgnored public private(set) var latest = 0
    /// The turn still getting ready before it plays, if any: a lookup is on its way.
    public private(set) var preparing: Int?

    public init() {}

    /// A new request's turn, ending every one before it.
    public func take() -> Int {
        latest += 1
        preparing = nil
        return latest
    }

    public func isLatest(_ turn: Int) -> Bool { turn == latest }

    /// Runs a wait for `turn`, as part of getting it ready.
    /// - Returns: what the wait gave, or nil when a newer turn or a stop came meanwhile.
    public func prepare<Value>(_ turn: Int, _ body: () async -> Value) async -> Value? {
        guard isLatest(turn) else { return nil }
        preparing = turn
        let value = await body()
        guard isLatest(turn) else { return nil }
        return value
    }

    /// The turn is ready to play, or has stopped trying.
    public func ready(_ turn: Int) {
        if preparing == turn { preparing = nil }
    }

    /// Pause or stop: a request still getting ready won't start.
    /// - Returns: whether one was.
    @discardableResult
    public func stop() -> Bool {
        guard preparing != nil else { return false }
        _ = take()
        return true
    }
}
