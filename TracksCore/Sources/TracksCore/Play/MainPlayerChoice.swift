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
    ///   - deviceIsHere: that device is connected.
    ///   - deviceHasSong: that device has a song to show.
    ///   - remembersDevice: the player has shown that device's song since it opened.
    ///   - hasLocalQueue: this device has something to play.
    public static func choose(hasSpeaker: Bool, controlsDevice: Bool, deviceIsHere: Bool, deviceHasSong: Bool, remembersDevice: Bool, hasLocalQueue: Bool) -> MainPlayerChoice {
        if hasSpeaker { return .speaker }
        if controlsDevice {
            if deviceIsHere, deviceHasSong { return .remote }
            // Gone, not finished: a device that's here with nothing playing has simply stopped,
            // and the player moves on as the Mac's does.
            if !deviceIsHere, remembersDevice { return .remoteGone }
        }
        return hasLocalQueue ? .local : .none
    }

    /// Whether the player has nothing left to show, and closes.
    public var closesPlayer: Bool { self == .none }
}

/// Another device's song being brought here, as Play on This iPhone does.
public enum RemoteMove {
    /// The device controlled once the move has finished: this one's own player if the song
    /// started here, and otherwise whatever was controlled by then, which is still the device
    /// it came from unless something else was chosen meanwhile.
    public static func controlled(afterMoving deviceID: String, succeeded: Bool, controlled: String?) -> String? {
        succeeded && controlled == deviceID ? nil : controlled
    }
}

/// Up Next somewhere else, kept in step with the song playing there between reads.
public enum ConnectedQueue {
    /// What's left once `current` is playing: the songs after it, at once, so a skip doesn't
    /// leave the song just played at the top of the list. Nil when `current` isn't in the list,
    /// which then needs reading again.
    public static func remaining<Item>(_ items: [Item], after current: String?, id: (Item) -> String) -> [Item]? {
        guard let current, let index = items.firstIndex(where: { id($0) == current }) else { return nil }
        return Array(items[(index + 1)...])
    }
}
