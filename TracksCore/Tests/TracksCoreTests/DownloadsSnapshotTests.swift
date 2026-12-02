import Foundation
import Testing
@testable import TracksCore

struct DownloadsSnapshotTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func song(_ id: String, album: String, bytes: Int64, daysAgo: Double) -> DownloadedSong {
        let track = LocalTrack(
            origin: .server(serverID: "s", songID: id),
            title: "Song \(id)",
            artist: "Artist",
            album: album,
            addedAt: now
        )
        return DownloadedSong(track: track, bytes: bytes, downloadedAt: now.addingTimeInterval(-daysAgo * 86_400))
    }

    @Test func `albums, their room and the queue follow the order chosen`() throws {
        let songs = [
            song("1", album: "Small", bytes: 10, daysAgo: 1),
            song("2", album: "Big", bytes: 300, daysAgo: 200),
            song("3", album: "Big", bytes: 200, daysAgo: 200),
        ]
        let snapshot = try DownloadReport.Snapshot.make(songs, facts: [:], order: .size, now: now)
        #expect(snapshot.songs.map(\.id) == snapshot.queue.map(\.id))
        #expect(snapshot.albums.map(\.title) == ["Big", "Small"])
        #expect(snapshot.albumBytes[snapshot.albums[0].id] == 500)
        #expect(snapshot.stats.songs == 3)
        // Never played and downloaded long ago: the two from Big could go.
        #expect(Set(snapshot.unplayed.map(\.id)) == Set(songs.filter { $0.track.album == "Big" }.map(\.id)))
        #expect(snapshot.unplayedBytes == 500)
    }

    @Test func `a cancelled snapshot gives nothing rather than an older answer`() async {
        let songs = (0..<50).map { song("\($0)", album: "A\($0 % 5)", bytes: 1, daysAgo: 1) }
        let task = Task { () -> DownloadReport.Snapshot? in
            withUnsafeCurrentTask { $0?.cancel() }
            return try? DownloadReport.Snapshot.make(songs, facts: [:], order: .recent)
        }
        #expect(await task.value == nil)
    }
}
