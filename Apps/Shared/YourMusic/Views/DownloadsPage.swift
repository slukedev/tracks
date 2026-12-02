import SwiftUI
import TracksCore

/// Everything downloaded to this iPhone, to look after: the room it takes against what's left,
/// what you play of it, what's coming down or couldn't, and the songs themselves, by album or
/// one by one, in the order you like. What you haven't played in months can go in one go.
struct DownloadsPage: View {
    var body: some View {
        #if os(macOS)
        LibraryDownloadsPage()
        #else
        DownloadsList()
        #endif
    }
}

#if os(iOS)
private struct DownloadsList: View {
    @Environment(YourMusic.self) private var music
    @Environment(Lidarr.self) private var lidarr
    @Environment(PlayFeed.self) private var feed
    @Environment(PlayerModel.self) private var player
    @AppStorage(Downloads.cellularKey) private var allowsCellular = true
    @AppStorage(AutomaticDownloads.storageKey) private var automaticDownloads = true
    @AppStorage(StreamQuality.downloadKey) private var downloadQuality = StreamQuality.original
    @AppStorage("downloadsOrder") private var order = DownloadReport.Order.recent
    @AppStorage("downloadsShowsSongs") private var showsSongs = false
    @State private var confirmsRemoveAll = false
    @State private var confirmsFreeingUp = false
    /// The room left on this iPhone, read when the page opens and after anything's removed.
    @State private var freeBytes: Int64?
    /// What's downloaded, sorted and counted off the main actor whenever it or your plays
    /// change, rather than on every redraw. Nil until first worked out.
    @State private var snapshot: DownloadReport.Snapshot?

    var body: some View {
        let downloads = music.downloads
        let snapshot: DownloadReport.Snapshot = snapshot ?? .empty
        let songs: [DownloadedSong] = snapshot.songs
        let unplayed: [DownloadedSong] = snapshot.unplayed
        let active: Set<String> = downloads.downloading
        let failed: [(LocalTrack, String)] = downloads.failures.keys.sorted().compactMap { id in music.index.track(id: id).map { ($0, downloads.failures[id] ?? "") } }
        let incoming = music.getMore.incoming
        list(snapshot, active: active, failed: failed, incoming: incoming)
        .animation(Design.Motion.row, value: showsSongs)
        .animation(Design.Motion.row, value: order)
        .toolbar {
            if !songs.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu("View Options", systemImage: "line.3.horizontal.decrease") {
                        Picker("Show", selection: $showsSongs) {
                            Label("Albums", systemImage: "square.stack").tag(false)
                            Label("Songs", systemImage: "music.note").tag(true)
                        }
                        .pickerStyle(.inline)
                        Picker("Sort By", selection: $order) {
                            ForEach(DownloadReport.Order.allCases) { order in
                                Text(title(of: order)).tag(order)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }
            }
        }
        .overlay {
            if self.snapshot != nil, songs.isEmpty, active.isEmpty, failed.isEmpty, incoming.isEmpty {
                ContentUnavailableView(
                    "Nothing Downloaded",
                    systemImage: "arrow.down.circle",
                    description: Text(automaticDownloads
                        ? "Songs you play from your servers download here by themselves, to play anywhere, even with no connection."
                        : "Download an album or song from its menu to play it anywhere, even with no connection.")
                )
            }
        }
        .navigationTitle("Downloads")
        .onChange(of: allowsCellular) { music.downloads.cellularSettingChanged() }
        .task(id: downloads.items.count) { freeBytes = await Self.freeSpace() }
        .task(id: SnapshotKey(items: downloads.itemsRevision, facts: feed.builtRevision, order: order)) {
            // A newer change cancels this one: an answer for songs since removed must never
            // land after the answer for what's there now.
            guard let made = await makeSnapshot(downloads.items, facts: feed.facts, order: order), !Task.isCancelled else { return }
            self.snapshot = made
        }
        // What Lidarr is fetching, as of now.
        .task { if lidarr.isSetUp { await lidarr.refreshActivity() } }
        .confirmationDialog("Remove All Downloads?", isPresented: $confirmsRemoveAll, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("They stay on your servers, to download again whenever you like.")
        }
        .confirmationDialog("Free Up \(LocalFormat.bytes(snapshot.unplayedBytes))?", isPresented: $confirmsFreeingUp, titleVisibility: .visible) {
            Button("Remove ^[\(unplayed.count) Song](inflect: true)", role: .destructive) {
                downloads.remove(Set(unplayed.map(\.id)))
            }
        } message: {
            Text("They stay on your servers, to download again whenever you like.")
        }
    }

    private func list(_ snapshot: DownloadReport.Snapshot, active: Set<String>, failed: [(LocalTrack, String)], incoming: [GetMore.Incoming]) -> some View {
        let songs: [DownloadedSong] = snapshot.songs
        return List {
            // What's under way first: it's what you come to check. Its own view, so each step
            // of a download redraws only its row, not the whole page.
            if !active.isEmpty {
                DownloadingSection(ids: active.sorted())
            }

            // What your server or Lidarr is fetching, before it comes down.
            if !incoming.isEmpty {
                Section("Requested") {
                    ForEach(incoming) { item in
                        IncomingRow(item: item)
                    }
                }
            }

            if !failed.isEmpty {
                failedSection(failed)
            }

            // The music, as the library's pages have it: Play and Shuffle, then the albums or
            // songs in the order chosen.
            if !songs.isEmpty {
                Section {
                    let context = PlayContext(kind: .songs, title: String(localized: "Downloads"))
                    let all = snapshot.queue
                    LibraryPlayButtons {
                        player.play(.local(all), from: context)
                    } shuffle: {
                        player.play(.local(all), from: context, shuffled: true)
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }

                Section {
                    if showsSongs {
                        ForEach(songs) { song in
                            songRow(song, in: snapshot.queue)
                        }
                    } else {
                        ForEach(snapshot.albums) { album in
                            albumRow(album, bytes: snapshot.albumBytes[album.id] ?? 0)
                        }
                    }
                }
            }

            // Looking after the room they take, below the music.
            if !songs.isEmpty || music.fileBytes > 0 {
                storageSection(snapshot)
            }

            Section {
                Toggle("Automatic Downloads", isOn: $automaticDownloads)
                Toggle("Download over Cellular", isOn: $allowsCellular)
                StreamQualityPicker(title: "Download Quality", selection: $downloadQuality)
            } footer: {
                let quality = AudioQualityWords.downloadDetail(downloadQuality.maxBitRate)
                Text(allowsCellular
                    ? "With Automatic Downloads, songs you play or add from your servers come down to this iPhone. \(quality) They don’t count against iCloud backup."
                    : "Downloads wait for Wi-Fi, and start by themselves when you’re back on it. \(quality)")
                    .contentTransition(.opacity)
            }

            if !songs.isEmpty {
                Section {
                    Button("Remove All Downloads", role: .destructive) { confirmsRemoveAll = true }
                }
            }
        }
    }

    // MARK: Parts

    private func storageSection(_ snapshot: DownloadReport.Snapshot) -> some View {
        let unplayed: [DownloadedSong] = snapshot.unplayed
        return Section {
            StorageBar(downloads: snapshot.stats.bytes, files: music.fileBytes, free: freeBytes)
                .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            if !snapshot.songs.isEmpty {
                statsGrid(snapshot.stats)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }
            if !unplayed.isEmpty {
                Button {
                    confirmsFreeingUp = true
                } label: {
                    LabeledContent {
                        Text(LocalFormat.bytes(snapshot.unplayedBytes))
                    } label: {
                        Label("Free Up Space", systemImage: "leaf")
                    }
                }
            }
        } header: {
            Text("Storage")
        } footer: {
            if !unplayed.isEmpty {
                Text("Free Up Space removes the ^[\(unplayed.count) song](inflect: true) you haven't played in three months. They stay on your servers, to download again whenever you like.")
            }
        }
    }

    private func failedSection(_ failed: [(LocalTrack, String)]) -> some View {
        Section {
            ForEach(failed, id: \.0.id) { (track: LocalTrack, reason: String) in
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                    Text(reason).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Button("Try Again", systemImage: "arrow.clockwise") { music.downloads.retryFailed() }
        } header: {
            Text("Couldn't Download")
        }
    }

    private func statsGrid(_ stats: DownloadReport.Stats) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
            GridRow {
                stat(stats.songs.formatted(), String(localized: "Songs"))
                stat(stats.albums.formatted(), String(localized: "Albums"))
                stat(stats.artists.formatted(), String(localized: "Artists"))
            }
            GridRow {
                stat(Duration.seconds(stats.duration).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 2)), String(localized: "To Listen To"))
                stat(stats.losslessShare.formatted(.percent.precision(.fractionLength(0))), String(localized: "Lossless"))
                stat(stats.neverPlayed.formatted(), String(localized: "Never Played"))
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func songRow(_ song: DownloadedSong, in queue: [LocalTrack]) -> some View {
        Button {
            player.play(.local(queue, startingAt: queue.firstIndex(of: song.track) ?? 0), from: .songs(String(localized: "Downloads")))
        } label: {
            HStack(spacing: 8) {
                LocalTrackRow(track: song.track, isCurrent: player.current?.local?.id == song.track.id)
                // A smaller copy says so beside its size: "MP3 · 128 kbps · 3.1 MB".
                Text(sizeLine(song))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Remove", systemImage: "trash", role: .destructive) { music.downloads.remove([song.id]) }
        }
        .contextMenu { LocalTrackMenu(track: song.track) }
    }

    /// The room a song takes, after its format when it's a smaller copy than the original.
    private func sizeLine(_ song: DownloadedSong) -> String {
        let size = LocalFormat.bytes(song.bytes)
        guard let item = music.downloads.items[song.id], item.isSmallerCopy,
              let quality = music.downloads.playback(for: song.id).flatMap(AudioQuality.init)
        else { return size }
        return "\(quality.label) · \(size)"
    }

    private func albumRow(_ album: LocalAlbum, bytes: Int64) -> some View {
        NavigationLink(value: PlayRoute.localAlbum(album.id)) {
            HStack(spacing: 12) {
                LocalCover(artwork: album.artwork, seed: album.title, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.displayTitle).lineLimit(1)
                    Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text("^[\(album.tracks.count) song](inflect: true) · \(LocalFormat.bytes(bytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
            .accessibilityElement(children: .combine)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .libraryRowInsets()
        .swipeActions {
            Button("Remove", systemImage: "trash", role: .destructive) {
                music.downloads.remove(Set(album.tracks.map(\.id)))
            }
        }
        .contextMenu { LocalAlbumMenu(album: album) }
    }

    private func title(of order: DownloadReport.Order) -> LocalizedStringKey {
        switch order {
        case .recent: "Recently Downloaded"
        case .title: "Title"
        case .artist: "Artist"
        case .size: "Size"
        case .leastPlayed: "Least Played"
        }
    }

    /// The room left on this iPhone for things people keep, as Settings counts it.
    @concurrent
    private static func freeSpace() async -> Int64? {
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

/// When the Downloads page works out what it shows again.
private struct SnapshotKey: Hashable {
    let items: Int
    let facts: Int?
    let order: DownloadReport.Order
}

/// ``DownloadReport/Snapshot`` off the main actor, each song as its file is, so a smaller
/// copy isn't counted as lossless. Nil when cancelled.
@concurrent
private func makeSnapshot(_ items: [String: Downloads.Item], facts: [String: SongFacts], order: DownloadReport.Order) async -> DownloadReport.Snapshot? {
    let songs = items.values.map { DownloadedSong(track: $0.keptTrack, bytes: $0.bytes, downloadedAt: $0.downloadedAt) }
    return try? DownloadReport.Snapshot.make(songs, facts: facts, order: order)
}

/// The songs coming down, each with how far along it is.
private struct DownloadingSection: View {
    let ids: [String]
    @Environment(YourMusic.self) private var music

    var body: some View {
        let downloads = music.downloads
        let active = ids.compactMap { id in music.index.track(id: id).map { ($0, downloads.progress[id] ?? 0) } }
        Section("Downloading") {
            ForEach(active, id: \.0.id) { track, progress in
                HStack(spacing: 12) {
                    LocalCover(artwork: track.artwork, seed: track.album ?? track.title, size: 44)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(track.title).lineLimit(1)
                        Group {
                            if downloads.sizeUnknown.contains(track.id) {
                                ProgressView()
                                    .progressViewStyle(.linear)
                            } else {
                                ProgressView(value: progress)
                            }
                        }
                        .tint(.accentColor)
                    }
                }
                .accessibilityElement(children: .combine)
                .swipeActions {
                    Button("Stop", systemImage: "xmark", role: .destructive) { downloads.cancel([track.id]) }
                }
            }
            let waiting = active.filter { downloads.isWaitingForWiFi($0.0.id, onCellular: music.network.isExpensive) }.count
            if waiting > 0 {
                Label("^[\(waiting) song](inflect: true) waiting for Wi-Fi", systemImage: "wifi")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
#endif

/// Room on this iPhone at a glance: downloads, songs you imported, and what's left, as a bar
/// in the style of Settings' storage page.
struct StorageBar: View {
    let downloads: Int64
    let files: Int64
    let free: Int64?

    var body: some View {
        let total = Double(max(1, downloads + files + (free ?? 0)))
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    Rectangle().fill(Color.accentColor)
                        .frame(width: max(downloads > 0 ? 3 : 0, proxy.size.width * Double(downloads) / total))
                    Rectangle().fill(Color.teal)
                        .frame(width: max(files > 0 ? 3 : 0, proxy.size.width * Double(files) / total))
                    Rectangle().fill(Color(.tertiarySystemFill))
                }
            }
            .frame(height: 10)
            .clipShape(.capsule)
            .accessibilityHidden(true)
            HStack(spacing: 14) {
                legend(color: .accentColor, title: "Downloads", bytes: downloads)
                if files > 0 { legend(color: .teal, title: "Imported", bytes: files) }
                if let free { legend(color: Color(.tertiarySystemFill), title: "Free", bytes: free) }
            }
        }
    }

    private func legend(color: Color, title: LocalizedStringKey, bytes: Int64) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(title).foregroundStyle(.secondary)
            Text(LocalFormat.bytes(bytes)).monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }
}

/// Shuffles every song on this iPhone: what's downloaded, and your own files.
struct ShuffleDownloadsButton: View {
    @Environment(YourMusic.self) private var music
    @Environment(PlayerModel.self) private var player

    var body: some View {
        let songs = music.tracks(for: .downloaded).filter(music.isPlayable)
        Button("Shuffle Downloads", systemImage: "shuffle") {
            player.play(.local(songs), from: .songs(String(localized: "Downloads")), shuffled: true)
        }
        .disabled(songs.isEmpty)
    }
}
