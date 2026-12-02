import Testing
import Foundation
import SwiftData
import Synchronization
@testable import TracksCore

/// Which saves should reload which widget. Missing one leaves a widget stale for up to 15
/// minutes; reloading on every save wastes WidgetKit's reload budget on scrobbles and
/// playlist writes.
@MainActor
@Suite("Widget faces")
struct WidgetFacesTests {
    let store: TracksStore
    /// Midday, well clear of the day boundary.
    let now = Date(timeIntervalSince1970: 1_700_049_600)
    let calendar: Calendar

    init() throws {
        store = try TracksStore(inMemory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        self.calendar = calendar
    }

    @discardableResult
    func capture(_ title: String, minutesAgo: Double, artworkURL: String? = nil) -> Capture {
        let capture = Capture(
            songID: "id-\(title)",
            title: title,
            artistName: "Artist",
            artworkURL: artworkURL,
            capturedAt: now.addingTimeInterval(-minutesAgo * 60),
            deviceID: "this-device"
        )
        store.context.insert(capture)
        return capture
    }

    /// What the app compares.
    func faces() throws -> WidgetFaces {
        try store.widgetFaces(now: now, calendar: calendar)
    }

    @Test("the background read sees what the main context saved")
    func backgroundMatchesMain() async throws {
        capture("First", minutesAgo: 10, artworkURL: "https://example.test/a.jpg")
        capture("Second", minutesAgo: 1)
        try store.context.save()

        let background = try await store.widgetFacesInBackground(now: now, calendar: calendar)
        #expect(background == (try faces()))
    }

    @Test("a new capture changes every widget")
    func newCaptureChangesAll() throws {
        capture("First", minutesAgo: 10)
        try store.context.save()
        let before = try faces()

        capture("Second", minutesAgo: 1)
        try store.context.save()

        #expect(try faces().kindsChanged(since: before) == [WidgetKind.lastPlayed, WidgetKind.today, WidgetKind.listening, WidgetKind.topSongs])
    }

    /// These happen for every song and show on no widget.
    @Test("a scrobble, a playlist write and a catalog lookup change no widget")
    func bookkeepingChangesNothing() throws {
        let song = capture("Song", minutesAgo: 5)
        try store.context.save()
        let before = try faces()

        song.scrobbledAt = now
        song.needsPlaylistWrite = false
        song.addedToPlaylistAt = now
        song.catalogLookupAttempts += 1
        try store.context.save()

        #expect(try faces().kindsChanged(since: before).isEmpty)
    }

    /// A radio song's cover arrives from the catalog after the row is saved.
    @Test("a cover arriving changes the widgets showing that song")
    func artworkChangesSongWidgets() throws {
        let song = capture("Song", minutesAgo: 5)
        try store.context.save()
        let before = try faces()

        song.artworkURL = "https://is1-ssl.mzstatic.com/image/thumb/cover/100x100bb.jpg"
        try store.context.save()

        #expect(try faces().kindsChanged(since: before) == [WidgetKind.lastPlayed, WidgetKind.today, WidgetKind.topSongs])
    }

    @Test("forgetting a song changes every widget it counted in")
    func forgettingChangesAll() throws {
        capture("Keep", minutesAgo: 20)
        capture("Forget", minutesAgo: 5)
        try store.context.save()
        let before = try faces()

        let suite = "com.luke.tracks.tests.\(UUID().uuidString)"
        defer { ScratchDefaults.remove(suiteName: suite) }
        try store.forgetSong(title: "Forget", artistName: "Artist", settings: CaptureSettings(suiteName: suite))

        #expect(try faces().kindsChanged(since: before) == [WidgetKind.lastPlayed, WidgetKind.today, WidgetKind.listening, WidgetKind.topSongs])
    }

    /// Sync can bring in a song another device played days ago. It isn't the latest or from
    /// today, but it adds to the week.
    @Test("a song from earlier in the week changes only Listening")
    func olderSongChangesListening() throws {
        capture("Today", minutesAgo: 10)
        try store.context.save()
        let before = try faces()

        capture("Two days ago", minutesAgo: 2 * 24 * 60)
        try store.context.save()

        #expect(try faces().kindsChanged(since: before) == [WidgetKind.listening, WidgetKind.topSongs])
    }

    /// The artwork backfill touches rows below what any widget shows.
    @Test("a change below the last row any widget shows changes nothing")
    func changeOutOfSightChangesNothing() throws {
        let oldest = capture("Oldest", minutesAgo: 100)
        for index in 0..<WidgetReading.mostTodayRows {
            capture("Song \(index)", minutesAgo: Double(index))
        }
        try store.context.save()
        let before = try faces()

        oldest.artworkURL = "https://is1-ssl.mzstatic.com/image/thumb/cover/100x100bb.jpg"
        try store.context.save()

        #expect(try faces().kindsChanged(since: before).isEmpty)
    }

    /// A fetch limit of zero means no limit, and Last Played asks for zero Today rows.
    @Test("asking for no rows of today reads none")
    func zeroLimitReadsNothing() throws {
        capture("First", minutesAgo: 20)
        capture("Second", minutesAgo: 10)
        try store.context.save()

        let reading = try store.widgetReading(todayLimit: 0, now: now, calendar: calendar)

        #expect(reading.today.isEmpty)
        #expect(reading.lastPlayed?.title == "Second")
    }

    /// `WidgetRefresher` observes `didSave` with the main context as the object.
    @Test("saving the store's context posts didSave, and an empty save posts nothing")
    func saveIsAnnounced() throws {
        let announced = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave,
            object: store.context,
            queue: nil
        ) { _ in announced.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        capture("Song", minutesAgo: 1)
        try store.context.save()
        try store.context.save()

        #expect(announced.withLock { $0 } == 1)
    }

    // MARK: - Top Songs

    /// Another play of the song already on top is the commonest save of all. It moves the
    /// Listening totals but not the Top Songs covers, so only Listening spends a reload.
    @Test("another play of the top song changes Listening, not Top Songs")
    func replayingTopSongKeepsTopSongs() throws {
        capture("Favourite", minutesAgo: 60)
        capture("Favourite", minutesAgo: 40)
        capture("Other", minutesAgo: 30)
        try store.context.save()
        let before = try faces()

        capture("Favourite", minutesAgo: 1)
        try store.context.save()

        #expect(!(try faces().kindsChanged(since: before)).contains(WidgetKind.topSongs))
        #expect(try faces().kindsChanged(since: before).contains(WidgetKind.listening))
    }

    @Test("a song played more often overtakes, and Top Songs reloads")
    func overtakingChangesTopSongs() throws {
        capture("Leader", minutesAgo: 90)
        capture("Leader", minutesAgo: 80)
        capture("Chaser", minutesAgo: 70)
        try store.context.save()
        let before = try faces()

        capture("Chaser", minutesAgo: 20)
        capture("Chaser", minutesAgo: 10)
        try store.context.save()

        #expect(try faces().kindsChanged(since: before).contains(WidgetKind.topSongs))
        let top = try store.widgetTopSongs(limit: 4, now: now, calendar: calendar)
        #expect(top.map(\.title) == ["Chaser", "Leader"])
        #expect(top.map(\.count) == [3, 2])
    }

    /// Seven days counting today: a song from the eighth day back has fallen off, and one from
    /// later than now (a clock that moved back) isn't counted yet.
    @Test("only the last seven days count, today included")
    func topSongsWindow() throws {
        let day = 24.0 * 60
        capture("Six days ago", minutesAgo: 6 * day)
        capture("Eight days ago", minutesAgo: 8 * day)
        capture("Eight days ago", minutesAgo: 8 * day + 5)
        capture("In the future", minutesAgo: -30)
        try store.context.save()

        let top = try store.widgetTopSongs(limit: 4, now: now, calendar: calendar)
        #expect(top.map(\.title) == ["Six days ago"])
        #expect(try store.widgetTopSongs(limit: 0, now: now, calendar: calendar).isEmpty)
    }

    @Test("Top Songs stops at its limit, most played first")
    func topSongsLimit() throws {
        for (index, title) in ["A", "B", "C", "D", "E"].enumerated() {
            for play in 0...index {
                capture(title, minutesAgo: Double(100 - index * 10 - play))
            }
        }
        try store.context.save()

        let top = try store.widgetTopSongs(limit: WidgetReading.mostTopSongs, now: now, calendar: calendar)
        #expect(top.map(\.title) == ["E", "D", "C", "B"])
    }
}
