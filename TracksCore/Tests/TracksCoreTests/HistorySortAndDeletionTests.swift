import Foundation
import SwiftData
import Testing
@testable import TracksCore

/// History's sort orders and pages, read through a real store, and its undoable delete from
/// the list's first tap to the store's save: the same session, loader and sections the
/// iPhone's History screen uses.
@MainActor
@Suite("Sorting History and deleting plays with undo", .timeLimit(.minutes(1)))
struct HistorySortAndDeletionTests {
    private let store: TracksStore
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        store = try TracksStore(inMemory: true)
    }

    @discardableResult
    private func play(_ title: String, by artist: String = "Ana", album: String? = nil, kind: CaptureKind = .onDemand, at minutes: Double) throws -> Capture {
        let capture = Capture(songID: "", title: title, artistName: artist, albumTitle: album, kind: kind, capturedAt: start.addingTimeInterval(minutes * 60))
        store.context.insert(capture)
        try store.context.save()
        return capture
    }

    private func titles(_ field: HistorySort.Field, _ order: SortOrder) throws -> [String] {
        try store.context.fetch(FetchDescriptor<Capture>(sortBy: HistorySort(field: field, order: order).descriptors)).map(\.title)
    }

    private var stored: [String] {
        get throws { try store.context.fetch(FetchDescriptor<Capture>(sortBy: [SortDescriptor(\.capturedAt)])).map(\.title) }
    }

    /// Four plays that come out in a different order for every field and both directions.
    private func fourPlays() throws -> [Capture] {
        [
            try play("Charlie 10", by: "beta", album: "Zed", kind: .radio, at: 1),
            try play("alpha", by: "Alpha", album: "Echo", kind: .onDemand, at: 2),
            try play("Bravo", by: "Alpha", album: "able", kind: .imported, at: 3),
            try play("Charlie 2", by: "gamma", album: "Mid", kind: .lastFM, at: 4),
        ]
    }

    // MARK: - Sorting

    @Test("Each field sorts the store both ways, names as people read them, ties newest first")
    func sortsByEachField() throws {
        try fourPlays()

        #expect(try titles(.played, .reverse) == ["Charlie 2", "Bravo", "alpha", "Charlie 10"])
        #expect(try titles(.played, .forward) == ["Charlie 10", "alpha", "Bravo", "Charlie 2"])
        // "2" before "10", whatever the case.
        #expect(try titles(.title, .forward) == ["alpha", "Bravo", "Charlie 2", "Charlie 10"])
        #expect(try titles(.title, .reverse) == ["Charlie 10", "Charlie 2", "Bravo", "alpha"])
        // The two plays by Alpha stay newest first whichever way the artists run.
        #expect(try titles(.artist, .forward) == ["Bravo", "alpha", "Charlie 10", "Charlie 2"])
        #expect(try titles(.artist, .reverse) == ["Charlie 2", "Charlie 10", "Bravo", "alpha"])
        #expect(try titles(.album, .forward) == ["Bravo", "alpha", "Charlie 2", "Charlie 10"])
        #expect(try titles(.album, .reverse) == ["Charlie 10", "Charlie 2", "alpha", "Bravo"])
        // By kind: imported, lastFM, onDemand, radio.
        #expect(try titles(.source, .forward) == ["Bravo", "Charlie 2", "alpha", "Charlie 10"])
        #expect(try titles(.source, .reverse) == ["Charlie 10", "alpha", "Charlie 2", "Bravo"])
    }

    @Test("Choosing the chosen field turns it around; another starts in its own first order")
    func choosingAField() {
        let byTitle = HistorySort.played.choosing(.title)
        #expect(byTitle == HistorySort(field: .title, order: .forward))
        #expect(byTitle.choosing(.title) == HistorySort(field: .title, order: .reverse))
        #expect(byTitle.choosing(.played) == .played)
        #expect(HistorySort.played.choosing(.played) == HistorySort(field: .played, order: .forward))
        #expect(HistorySort.played.isByDay)
        #expect(!byTitle.isByDay)
    }

    @Test("A stored order reads back, and anything else is refused", arguments: [(String, HistorySort?)]([
        ("title.forward", HistorySort(field: .title, order: .forward)),
        ("played.reverse", HistorySort.played),
        ("album", nil),
        ("album.sideways", nil),
        ("genre.forward", nil),
        ("", nil),
    ]))
    func storedOrder(raw: String, expected: HistorySort?) {
        #expect(HistorySort(rawValue: raw) == expected)
        if let expected { #expect(expected.rawValue == raw) }
    }

    // MARK: - Pages

    @Test("A sorted page is read off the main actor, in order, and the next page carries on from it")
    func sortedPages() async throws {
        try fourPlays()
        try play("Delta", at: 5)
        var descriptor = FetchDescriptor<Capture>(sortBy: HistorySort(field: .title, order: .reverse).descriptors)
        descriptor.fetchLimit = 2

        let first = try await HistoryPages.identifiers(descriptor, in: store.container)
        #expect(try HistoryPages.plays(first, in: store.context).map(\.title) == ["Delta", "Charlie 10"])
        #expect(HistoryPages.hasMore(read: first.count, limit: 2))

        descriptor.fetchLimit = 4
        let second = try await HistoryPages.identifiers(descriptor, in: store.container)
        #expect(Array(second.prefix(2)) == first)
        let firstPlays = try HistoryPages.plays(first, in: store.context)
        let secondPlays = try HistoryPages.plays(second, reusing: firstPlays, in: store.context)
        #expect(secondPlays.map(\.title) == ["Delta", "Charlie 10", "Charlie 2", "Bravo"])
        // The plays already on screen are the same objects, not read again.
        #expect(secondPlays[0] === firstPlays[0] && secondPlays[1] === firstPlays[1])

        descriptor.fetchLimit = 10
        let all = try await HistoryPages.identifiers(descriptor, in: store.container)
        #expect(all.count == 5)
        #expect(!HistoryPages.hasMore(read: all.count, limit: 10))
    }

    @Test("A play deleted after its page was read is skipped, the rest keep their order")
    func pageSkipsDeleted() async throws {
        let plays = try fourPlays()
        let ids = try await HistoryPages.identifiers(FetchDescriptor<Capture>(sortBy: HistorySort(field: .title, order: .forward).descriptors), in: store.container)
        try store.deletePlays([plays[2].persistentModelID])
        #expect(try HistoryPages.plays(ids, in: store.context).map(\.title) == ["alpha", "Charlie 2", "Charlie 10"])
    }

    @Test("A page whose last plays wait on Undo still asks for the next one")
    func pageOfHiddenPlaysStillPages() throws {
        let plays = try fourPlays()
        let page = Array(plays.reversed().prefix(2))
        let hidden = Set(page.map(\.persistentModelID))
        let sections = HistoryDay.sections(of: page, hiding: hidden, byDay: true, hasMore: true, oldestDay: nil)
        #expect(sections.isEmpty)
        // Counted on what was read, not on what's left showing.
        #expect(HistoryPages.hasMore(read: page.count, limit: 2))
    }

    @Test("The oldest day on a page shows the store's count, less its plays waiting on Undo")
    func oldestDayCount() throws {
        // Three plays one day, two the next.
        let day1 = try [0, 10, 20].map { try play("Old \($0)", at: Double($0)) }
        let day2 = try [0, 10].map { try play("New \($0)", at: 24 * 60 + Double($0)) }
        // 08:00 to 08:20 UTC, well inside one day.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let page = Array((day1 + day2).reversed().prefix(4))
        let oldest = calendar.startOfDay(for: day1[0].capturedAt)
        let nextDay = start.addingTimeInterval(24 * 60 * 60)
        let inStore = try store.context.fetchCount(FetchDescriptor<Capture>(predicate: #Predicate { $0.capturedAt < nextDay }))
        #expect(inStore == 3)

        let full = HistoryDay.sections(of: page, hiding: [], byDay: true, hasMore: true, oldestDay: (oldest, inStore), calendar: calendar)
        #expect(full.map(\.count) == [2, 3])
        #expect(full.last?.captures.count == 2)

        let waiting: Set = [day1[2].persistentModelID]
        let hiding = HistoryDay.sections(of: page, hiding: waiting, byDay: true, hasMore: true, oldestDay: (oldest, inStore), calendar: calendar)
        #expect(hiding.map(\.count) == [2, 2])
        #expect(hiding.last?.captures.map(\.title) == ["Old 10"])

        // In another order the page is one run with no day counts to fix.
        let sorted = HistoryDay.sections(of: page, hiding: waiting, byDay: false, hasMore: true, oldestDay: (oldest, inStore), calendar: calendar)
        #expect(sorted.count == 1)
        #expect(sorted[0].count == 3)
    }

    // MARK: - Deleting with Undo

    private func session(released: @escaping @MainActor () -> Void = {}, remove: (@MainActor (Set<PersistentIdentifier>) throws -> Void)? = nil) -> HistoryDeleteSession {
        HistoryDeleteSession(store: store, released: released, remove: remove)
    }

    private func waitUntil(_ condition: @MainActor () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("Undo shows the plays again, the store never loses them, and Last.fm can have them back")
    func undoKeepsThePlays() throws {
        let plays = try fourPlays()
        var releases = 0
        let deletes = session(released: { releases += 1 })
        let chosen: Set = [plays[0].persistentModelID, plays[1].persistentModelID]

        deletes.delete(chosen, undoFor: .seconds(60))
        #expect(deletes.deletion.pending == chosen)
        #expect(deletes.count == 2)
        #expect(store.playsAwaitingDeletion == chosen)
        #expect(try stored.count == 4)

        deletes.undo()
        #expect(!deletes.canUndo)
        #expect(store.playsAwaitingDeletion.isEmpty)
        #expect(releases == 1)
        deletes.commit()
        #expect(try stored.count == 4)
        #expect(releases == 1)
    }

    @Test("The offer ends on its own once its time is up, and the store loses the plays then")
    func timerCommits() async throws {
        let plays = try fourPlays()
        let deletes = session()
        deletes.delete([plays[0].persistentModelID], undoFor: .milliseconds(50))
        #expect(try stored.count == 4)

        try await waitUntil { try stored.count == 3 }
        #expect(try stored == ["alpha", "Bravo", "Charlie 2"])
        #expect(!deletes.canUndo)
        #expect(store.playsAwaitingDeletion.isEmpty)
    }

    @Test("Undo cancels the timer, so the plays stay")
    func undoCancelsTheTimer() async throws {
        let plays = try fourPlays()
        let deletes = session()
        deletes.delete([plays[0].persistentModelID], undoFor: .milliseconds(30))
        deletes.undo()
        try await Task.sleep(for: .milliseconds(150))
        #expect(try stored.count == 4)
    }

    @Test("Control Center or a call's banner leaves the offer up; the background ends it")
    func backgroundCommits() throws {
        let plays = try fourPlays()
        let deletes = session()
        deletes.delete([plays[3].persistentModelID], undoFor: .seconds(60))

        deletes.appChanged(to: .inactive)
        deletes.appChanged(to: .active)
        #expect(deletes.canUndo)
        #expect(try stored.count == 4)

        deletes.appChanged(to: .background)
        #expect(!deletes.canUndo)
        #expect(try stored == ["Charlie 10", "alpha", "Bravo"])
    }

    @Test("Leaving History ends the offer and deletes the plays")
    func disappearingCommits() throws {
        let plays = try fourPlays()
        var releases = 0
        let deletes = session(released: { releases += 1 })
        deletes.delete([plays[1].persistentModelID], undoFor: .seconds(60))
        // What the screen calls from onDisappear.
        deletes.commit()
        #expect(try stored == ["Charlie 10", "Bravo", "Charlie 2"])
        #expect(releases == 1)
    }

    @Test("A second delete commits the first, which can no longer be undone")
    func secondDeleteCommitsTheFirst() throws {
        let plays = try fourPlays()
        let deletes = session()
        deletes.delete([plays[0].persistentModelID, plays[1].persistentModelID], undoFor: .seconds(60))

        deletes.delete([plays[2].persistentModelID, plays[1].persistentModelID], undoFor: .seconds(60))
        #expect(try stored == ["Bravo", "Charlie 2"])
        #expect(deletes.count == 1)
        #expect(store.playsAwaitingDeletion == [plays[2].persistentModelID])

        deletes.undo()
        #expect(try stored == ["Bravo", "Charlie 2"])
    }

    @Test("The count is of plays still there: a sync may have removed some while they were selected")
    func countsWhatIsThere() throws {
        let plays = try fourPlays()
        let ids = plays.map(\.persistentModelID)
        try store.deletePlays([ids[0]])

        let deletes = session()
        deletes.delete(Set(ids.prefix(3)), undoFor: .seconds(60))
        #expect(deletes.count == 2)
        #expect(deletes.deletion.pending == Set(ids[1...2]))
    }

    @Test("Deleting plays already sent to Last.fm says they stay there")
    func notesScrobbled() throws {
        let plays = try fourPlays()
        plays[1].scrobbledAt = start
        try store.context.save()
        let deletes = session()

        deletes.delete([plays[0].persistentModelID], undoFor: .seconds(60))
        #expect(!deletes.includesScrobbled)
        deletes.delete([plays[1].persistentModelID, plays[2].persistentModelID], undoFor: .seconds(60))
        #expect(deletes.includesScrobbled)
    }

    @Test("A delete the store refuses shows the plays again and says so")
    func failedDeleteRestores() throws {
        struct Refused: Error {}
        let plays = try fourPlays()
        let deletes = session(remove: { _ in throw Refused() })
        let chosen: Set = [plays[0].persistentModelID, plays[1].persistentModelID]
        deletes.delete(chosen, undoFor: .seconds(60))
        let generation = deletes.deletion.generation

        deletes.commit()
        #expect(deletes.failedCount == 2)
        #expect(!deletes.canUndo)
        #expect(deletes.deletion.generation != generation)
        #expect(HistoryDay.sections(of: plays, hiding: deletes.deletion.pending, byDay: false, hasMore: false, oldestDay: nil).first?.captures.count == 4)
        #expect(try stored.count == 4)
    }

    @Test("Deleting nothing new changes nothing")
    func nothingNew() throws {
        let plays = try fourPlays()
        let deletes = session()
        deletes.delete([plays[0].persistentModelID], undoFor: .seconds(60))
        let generation = deletes.deletion.generation
        deletes.delete([plays[0].persistentModelID], undoFor: .seconds(60))
        deletes.delete([], undoFor: .seconds(60))
        #expect(deletes.deletion.generation == generation)
        #expect(deletes.count == 1)
    }
}
