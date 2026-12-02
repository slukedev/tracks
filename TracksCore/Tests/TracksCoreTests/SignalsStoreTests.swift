import Foundation
import Testing
@testable import TracksCore

struct SignalsStoreTests {
    @Test func `skips kept for later are on disk once pending writes are flushed`() throws {
        let suite = "SignalsStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SignalsStore(defaults: defaults)
        let writer = store.writer(delay: .seconds(3600))

        var signals = ListeningSignals()
        signals.recordSkip(of: "song")
        signals.recordSkip(of: "song")
        writer.keep(signals)
        #expect(store.load().recentSkips(of: "song") == 0)

        // What the player does as it pauses, and the app as it leaves the screen.
        writer.flush()
        #expect(store.load().recentSkips(of: "song") == 2)
    }
}
