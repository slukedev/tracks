import Foundation

/// Opens this device's relay sessions one start per server at a time.
///
/// A start gives up the main actor for its network call, so a second tap, or Play straight
/// after a new queue, used to ask the server for another session before the first answered:
/// two relays for one device, one of them never heard. A start asked while another is on its
/// way to the same server waits for that one instead, and only a play that one didn't carry
/// is left for the caller to send. Starts on different servers don't wait on each other.
@MainActor
public final class RelayOpener {
    /// A session, and whether the play asked for went with it.
    public struct Opened: Sendable {
        public let session: TracksideRelaySession
        public let played: Bool
    }

    private struct Opening {
        let token: UUID
        let play: TracksideSpeakerPlayRequest?
        let task: Task<TracksideRelaySession, any Error>
    }

    private var opening: [String: Opening] = [:]

    public init() {}

    /// Whether a start is on its way to any server.
    public var isOpening: Bool { !opening.isEmpty }

    public func isOpening(on serverID: String) -> Bool { opening[serverID] != nil }

    /// Opens the session on `serverID`, starting it with `play`.
    /// - Parameter start: asks the server for a session with this play in it.
    /// - Throws: the start's error. A start on its way that fails fails the same ask too; a
    ///   play waiting on a start that carried another play, or none, tries its own.
    public func open(
        serverID: String,
        play: TracksideSpeakerPlayRequest?,
        start: @escaping @Sendable (TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession
    ) async throws -> Opened {
        if let pending = opening[serverID] {
            let same = play == nil || pending.play == play
            do {
                let session = try await pending.task.value
                if !session.hasEnded { return Opened(session: session, played: same) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if same { throw error }
            }
            // Another ask may have started a new one while this waited.
            if let newer = opening[serverID], newer.token != pending.token {
                return try await open(serverID: serverID, play: play, start: start)
            }
        }
        let token = UUID()
        let task = Task { try await start(play) }
        opening[serverID] = Opening(token: token, play: play, task: task)
        defer { if opening[serverID]?.token == token { opening[serverID] = nil } }
        return Opened(session: try await task.value, played: true)
    }

    /// What to do with a session that opened for a start: keep it, as this device's relay,
    /// or end it, as nothing here will play it.
    public enum Keep: Sendable, Equatable {
        case adopt
        case end
    }

    /// A session opened on `serverID` while the relay now plays from `current`: kept when it's
    /// the same server, whether or not a newer tap took over, since it's this device's
    /// relay there. One left on another server would play to no one.
    public static func keep(openedOn serverID: String, current: String?) -> Keep {
        serverID == current ? .adopt : .end
    }

    /// Forgets the starts on their way: the server was lost, or this device's relay reset.
    public func reset(_ serverID: String? = nil) {
        if let serverID { opening[serverID] = nil } else { opening = [:] }
    }
}

/// How long the relay waits for a new generation's first audio, and what it says when none
/// comes. Music Assistant can take a while to bring the first audio of a service's song
/// (licences, rate limits), so a playlist with nothing in it yet is read again for about 30
/// seconds before giving up; once audio has played, a failure is a real one and gives up sooner.
public enum RelayFirstAudio {
    static let beforeAudio: [Duration] = [.milliseconds(1_500), .seconds(2), .seconds(3), .seconds(4), .seconds(5), .seconds(5), .seconds(5), .seconds(5)]
    static let afterAudio: [Duration] = [.milliseconds(500), .seconds(1), .milliseconds(1_500), .seconds(2)]

    /// The wait before reading the session again for this try, or nil once it's time to give up.
    public static func delay(try attempt: Int, hasPlayedAudio: Bool) -> Duration? {
        let waits = hasPlayedAudio ? afterAudio : beforeAudio
        return waits.indices.contains(attempt) ? waits[attempt] : nil
    }

    /// How long a playlist may sit without audio, and without failing, before it's read
    /// again as one that failed: a stream that never starts doesn't say so.
    public static let silence: Duration = .seconds(4)

    /// How long the tries before audio wait in all, about 30 seconds.
    public static var beforeAudioInAll: Duration { beforeAudio.reduce(.zero, +) }

    /// Where a play stopped short with no music: Music Assistant never took this device as a
    /// player, or took the play and sent nothing. Nil when the session says neither.
    public static func stalled(_ state: TracksideRelaySession.State?) -> String? {
        switch state {
        case .starting: String(localized: "Music Assistant didn't connect to this device. Your server's dashboard says why.")
        case .ready, .paused: String(localized: "Music Assistant didn't send any music. Your server's dashboard says why.")
        default: nil
        }
    }
}
