import Foundation

/// The speaker picked in Devices or Play On, which gets everything played after it: new
/// queues go there, and music started here some other way moves there as it starts.
///
/// It stays chosen across restarts and while the speaker or its server drops out, until this
/// device or another speaker is chosen, it's gone from its server, or nothing has played on
/// it for ``idleRelease``.
public struct SpeakerChoice: Codable, Sendable, Equatable {
    /// How long a chosen speaker stays chosen with nothing playing on it.
    public static let idleRelease: TimeInterval = 30 * 60

    public let address: SpeakerAddress
    /// When it was chosen, or last seen playing.
    public private(set) var playedAt: Date
    /// Playing when last seen: the idle clock waits until it's seen stopped.
    public private(set) var isPlaying = false

    public init(_ address: SpeakerAddress, at date: Date) {
        self.address = address
        playedAt = date
    }

    /// What the server says of the chosen speaker.
    public enum Sighting: Sendable, Equatable {
        /// Playing, buffering, or a queue on its way there.
        case playing
        /// Listed and not playing: paused, stopped, turned off or offline.
        case quiet
        /// Its server's list was read and it isn't in it, or the server was removed.
        case gone
        /// Nothing to go on: the server isn't connected yet, can't be reached, or can't reach
        /// its speakers.
        case unknown
    }

    /// The speaker as its server's board shows it. An empty list counts as nothing to go on:
    /// it's what a server shows between reaching its speakers again and reading them.
    public static func sighting(of address: SpeakerAddress, on board: SpeakerBoard?, serverIsKnown: Bool) -> Sighting {
        guard serverIsKnown else { return .gone }
        guard let board, board.isLoaded, board.isServerReachable, board.state == .ok, !board.speakers.isEmpty else { return .unknown }
        guard let speaker = board.speaker(address.speakerID) else { return .gone }
        guard speaker.isReachable else { return .quiet }
        return speaker.isPlaying || board.isConnecting(address.speakerID) ? .playing : .quiet
    }

    /// The choice once the speaker is seen as `sighting` at `now`, or nil once it's let go.
    public func seen(_ sighting: Sighting, at now: Date) -> SpeakerChoice? {
        var next = self
        switch sighting {
        case .gone:
            return nil
        case .playing:
            next.playedAt = now
            next.isPlaying = true
            return next
        case .quiet, .unknown:
            // It played until now, however long since it last said so.
            if isPlaying {
                next.playedAt = now
                next.isPlaying = false
            }
            return next.releaseDate.map { now >= $0 } == true ? nil : next
        }
    }

    /// When it's let go unless it plays before then. Nil while it plays.
    public var releaseDate: Date? {
        isPlaying ? nil : playedAt.addingTimeInterval(Self.idleRelease)
    }

    // MARK: - Where music goes

    /// Whether music started here goes to the chosen speaker: only when it's started in
    /// Tracks itself, on the same terms on iPhone and Mac. Music from the car, the Lock Screen,
    /// media keys, AirPods or Siri while Tracks is away plays here, and the speaker is let go.
    /// - Parameters:
    ///   - appIsInFront: Tracks' window is open and in use: the app in front on Mac, a scene
    ///     in the foreground on iPhone.
    ///   - carIsConnected: CarPlay shows Tracks: what plays is meant for the car.
    public static func follows(appIsInFront: Bool, carIsConnected: Bool) -> Bool {
        appIsInFront && !carIsConnected
    }

    // MARK: - Kept across restarts

    /// The choice saved before the app closed, unless it's been idle too long since. One that
    /// was playing then counts as stopping when it was last seen.
    public static func load(from defaults: UserDefaults, forKey key: String, at now: Date) -> SpeakerChoice? {
        guard let data = defaults.data(forKey: key) else { return nil }
        guard var choice = try? JSONDecoder().decode(SpeakerChoice.self, from: data) else {
            defaults.removeObject(forKey: key)
            return nil
        }
        choice.isPlaying = false
        guard let kept = choice.seen(.unknown, at: now) else {
            defaults.removeObject(forKey: key)
            return nil
        }
        return kept
    }

    public func save(to defaults: UserDefaults, forKey key: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }

    public static func forget(in defaults: UserDefaults, forKey key: String) {
        defaults.removeObject(forKey: key)
    }

    // MARK: - New queues

    /// A queue for the chosen speaker: the songs its server can play, in order, starting with
    /// the one asked for or the next it can play.
    /// - Parameter items: each song as the server knows it, nil for one it can't play.
    /// - Returns: the request, and which of `items` it starts with; nil when it can play none.
    public static func queue(_ items: [TracksideSpeakerPlayRequest.Item?], startingAt start: Int, shuffled: Bool, position: TimeInterval = 0, repeatMode: TracksideSpeaker.Repeat, context: TracksideSpeaker.Context?) -> (request: TracksideSpeakerPlayRequest, first: Int)? {
        var kept = items.indices.filter { items[$0] != nil }
        guard !kept.isEmpty else { return nil }
        var startAt = kept.firstIndex { $0 >= start } ?? 0
        let limit = TracksideSpeakerPlayRequest.itemLimit
        if kept.count > limit {
            let from = min(startAt, kept.count - limit)
            kept = Array(kept[from..<(from + limit)])
            startAt -= from
        }
        let request = TracksideSpeakerPlayRequest(
            items: kept.compactMap { items[$0] },
            mode: .replace,
            startIndex: startAt,
            position: kept[startAt] == start ? position : 0,
            shuffle: shuffled,
            repeatMode: repeatMode,
            context: context
        )
        return (request, kept[startAt])
    }
}
