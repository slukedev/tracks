import Foundation

/// Keeps ``ListeningSignals`` on this device, in the app's own defaults. `UserDefaults` is
/// safe from any thread, though not marked `Sendable`, so saves can run off the main actor.
public struct SignalsStore: @unchecked Sendable {
    public var defaults: UserDefaults
    public static let key = "playListeningSignals"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ListeningSignals {
        guard let data = defaults.data(forKey: Self.key),
              let signals = try? JSONDecoder().decode(ListeningSignals.self, from: data)
        else { return ListeningSignals() }
        return signals
    }

    public func save(_ signals: ListeningSignals) {
        guard let data = try? JSONEncoder().encode(signals) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// Saves the newest signals kept, off the caller's actor, a moment after a run of skips.
    public func writer(delay: Duration = .seconds(2)) -> CoalescingWriter<ListeningSignals> {
        CoalescingWriter(delay: delay) { [self] in save($0) }
    }
}
