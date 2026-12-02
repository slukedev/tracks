import Foundation

/// Opens this device's relay session one start at a time.
///
/// A start gives up the main actor for its network call, so a second tap, or Play straight
/// after a new queue, used to ask the server for another session before the first answered:
/// two relays for one device, one of them never heard. A start asked while another is on its
/// way to the same server waits for that one instead, and only a play that one didn't carry
/// is left for the caller to send.
@MainActor
public final class RelayOpener {
    /// A session, and whether the play asked for went with it.
    public struct Opened: Sendable {
        public let session: TracksideRelaySession
        public let played: Bool
    }

    private struct Opening {
        let token: UUID
        let serverID: String
        let play: TracksideSpeakerPlayRequest?
        let task: Task<TracksideRelaySession, any Error>
    }

    private var opening: Opening?

    public init() {}

    /// Whether a start is on its way.
    public var isOpening: Bool { opening != nil }

    /// Opens the session on `serverID`, starting it with `play`.
    /// - Parameter start: asks the server for a session with this play in it.
    /// - Throws: the start's error. A start on its way that fails fails the same ask too; a
    ///   play waiting on a start that carried another play, or none, tries its own.
    public func open(
        serverID: String,
        play: TracksideSpeakerPlayRequest?,
        start: @escaping @Sendable (TracksideSpeakerPlayRequest?) async throws -> TracksideRelaySession
    ) async throws -> Opened {
        if let pending = opening, pending.serverID == serverID {
            let same = play == nil || pending.play == play
            do {
                let session = try await pending.task.value
                if !session.hasEnded { return Opened(session: session, played: same) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if same { throw error }
            }
        }
        let token = UUID()
        let task = Task { try await start(play) }
        opening = Opening(token: token, serverID: serverID, play: play, task: task)
        defer { if opening?.token == token { opening = nil } }
        return Opened(session: try await task.value, played: true)
    }

    /// Forgets a start on its way: the server was lost, or this device's relay reset.
    public func reset() {
        opening = nil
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
