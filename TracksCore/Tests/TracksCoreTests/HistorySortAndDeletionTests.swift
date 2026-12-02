import Foundation
import SwiftData
import Testing
@testable import TracksCore

/// History's sort orders, read through a real store, and its undoable delete from the list's
/// first tap to the store's save.
@MainActor
@Suite("Sorting History and deleting plays with undo")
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

    private func titles(_ sort: HistorySort) throws -> [String] {
        try store.context.fetch(FetchDescriptor<Capture>(sortBy: sort.descriptors)).map(\.title)
    }

    @Test("Each field sorts the store both ways, names as people read them, ties newest first")
    func sortsByEachField() throws {
        try play("Track 10", by: "beta", album: "Zed", kind: .radio, at: 1)
        try play("track 2", by: "Alpha", album: nil, kind: .onDemand, at: 2)
        try play("Track 10", by: "Alpha", album: "able", kind: .imported, at: 3)

        #expect(try titles(.played) == ["Track 10", "track 2", "Track 10"])
        #expect(try titles(HistorySort(field: .played, order: .forward)) == ["Track 10", "track 2", "Track 10"])
        let byTitle = try store.context.fetch(FetchDescriptor<Capture>(sortBy: HistorySort(field: .title, order: .forward).descriptors))
        // "2" before "10", whatever the case, and the two "Track 10"s newest first.
        #expect(byTitle.map(\.title) == ["track 2", "Track 10", "Track 10"])
        #expect(byTitle.map(\.capturedAt) == [2, 3, 1].map { start.addingTimeInterval($0 * 60) })
        #expect(try titles(HistorySort(field: .title, order: .reverse)).first == "Track 10")
        let byArtist = try store.context.fetch(FetchDescriptor<Capture>(sortBy: HistorySort(field: .artist, order: .forward).descriptors))
        #expect(byArtist.map(\.artistName) == ["Alpha", "Alpha", "beta"])
        #expect(byArtist.first?.title == "Track 10")
        let byKind = try store.context.fetch(FetchDescriptor<Capture>(sortBy: HistorySort(field: .source, order: .forward).descriptors))
        #expect(byKind.map(\.kind) == [.imported, .onDemand, .radio])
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

    @Test("Undo shows the plays again and the store never loses them")
    func undoKeepsThePlays() throws {
        let kept = try play("Kept", at: 1)
        var deletion = HistoryDeletion<PersistentIdentifier>()
        #expect(deletion.delete([kept.persistentModelID]).isEmpty)
        #expect(deletion.hides(kept.persistentModelID))

        let undid = deletion.undo()
        #expect(undid)
        #expect(!deletion.hides(kept.persistentModelID))
        let undidAgain = deletion.undo()
        #expect(!undidAgain)
        try store.deletePlays(deletion.commit())
        #expect(try store.context.fetchCount(FetchDescriptor<Capture>()) == 1)
    }

    @Test("A second delete commits the first, which can no longer be undone")
    func secondDeleteCommitsTheFirst() throws {
        let first = try play("First", at: 1)
        let second = try play("Second", at: 2)
        let third = try play("Third", at: 3)
        var deletion = HistoryDeletion<PersistentIdentifier>()
        _ = deletion.delete([first.persistentModelID, second.persistentModelID])
        let generation = deletion.generation

        let committed = deletion.delete([third.persistentModelID, second.persistentModelID])
        #expect(committed == [first.persistentModelID, second.persistentModelID])
        #expect(deletion.generation != generation)
        try store.deletePlays(committed)
        #expect(try store.context.fetch(FetchDescriptor<Capture>()).map(\.title) == ["Third"])

        // Undo now brings back only the third, the one delete still pending.
        deletion.undo()
        #expect(!deletion.hides(third.persistentModelID))
        try store.deletePlays(deletion.commit())
        #expect(try store.context.fetch(FetchDescriptor<Capture>()).map(\.title) == ["Third"])
    }

    @Test("Committing deletes once; deleting nothing new changes nothing")
    func commitIsOnce() throws {
        let gone = try play("Gone", at: 1)
        try play("Stays", at: 2)
        var deletion = HistoryDeletion<PersistentIdentifier>()
        _ = deletion.delete([gone.persistentModelID])
        let generation = deletion.generation
        #expect(deletion.delete([gone.persistentModelID]).isEmpty)
        #expect(deletion.delete([PersistentIdentifier]()).isEmpty)
        #expect(deletion.generation == generation)

        let ids = deletion.commit()
        try store.deletePlays(ids)
        #expect(deletion.commit().isEmpty)
        // The same ids again, already gone from the store, are skipped.
        try store.deletePlays(ids)
        #expect(try store.context.fetch(FetchDescriptor<Capture>()).map(\.title) == ["Stays"])
    }
}
