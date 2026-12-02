import Foundation

/// Which song the main player shows, as Spotify Connect decides it: a speaker's while the music
/// is on one, another device's while that's the one being controlled, this device's otherwise.
public enum MainPlayerChoice: Equatable, Sendable {
    case speaker
    case remote
    /// The device being controlled went away with the player open. It stays on show, still,
    /// until it comes back or the player closes, rather than vanish mid-song.
    case remoteGone
    case local
    case none

    /// - Parameters:
    ///   - hasSpeaker: a speaker is controlled and has a song, or one on its way.
    ///   - controlsDevice: another device is the one being controlled.
    ///   - deviceHasSong: that device is here, with a song to show.
    ///   - remembersDevice: the player has shown that device's song since it opened.
    ///   - hasLocalQueue: this device has something to play.
    public static func choose(hasSpeaker: Bool, controlsDevice: Bool, deviceHasSong: Bool, remembersDevice: Bool, hasLocalQueue: Bool) -> MainPlayerChoice {
        if hasSpeaker { return .speaker }
        if controlsDevice {
            if deviceHasSong { return .remote }
            if remembersDevice { return .remoteGone }
        }
        return hasLocalQueue ? .local : .none
    }

    /// Whether the player has nothing left to show, and closes.
    public var closesPlayer: Bool { self == .none }
}
