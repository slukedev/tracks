import UIKit
import CarPlay
import MusicKit
import TracksCore

/// Search, as Music has it in the car: Siri at the top, then the keyboard where the car
/// allows it (many don't while moving), then what you searched for lately, each a tap from its
/// results.
extension CarPlaySceneDelegate {
    /// Where the phone keeps its recent searches, one list for each music source.
    private var recentSearchesKey: String {
        model.musicSource == .yourMusic ? "recentYourMusicSearches" : "recentMusicSearches"
    }

    static let recentSearchLimit = 8

    /// Search's rows, read again as the tab opens: the phone's recent searches change with
    /// nothing to say so.
    func refreshSearch() {
        guard interface != nil else { return }
        searchBuiltFor = model.musicSource
        update(search, searchSections())
    }

    private func searchSections() -> [CPListSection] {
        var sections: [CPListSection] = []
        if allowsKeyboard {
            let row = CPListItem(text: String(localized: "Search"), detailText: nil, image: CarPlayImages.symbol("keyboard", side: CPListItem.maximumImageSize.height, scale: scale), accessoryImage: nil, accessoryType: .disclosureIndicator)
            row.handler = { [weak self] _, completion in
                self?.showKeyboardSearch()
                completion()
            }
            sections.append(CPListSection(items: [row]))
        }
        let recents = RecentSearches.list(UserDefaults.standard.string(forKey: recentSearchesKey) ?? "").prefix(Self.recentSearchLimit)
        if !recents.isEmpty {
            let symbol = CarPlayImages.symbol("magnifyingglass", side: CPListItem.maximumImageSize.height, scale: scale)
            let rows = recents.map { term in
                let row = CPListItem(text: term, detailText: nil, image: symbol, accessoryImage: nil, accessoryType: .disclosureIndicator)
                row.handler = { [weak self] _, completion in
                    self?.open({ await self?.resultsPage(for: term) }, then: completion) ?? completion()
                }
                return row
            }
            sections.append(CPListSection(items: rows, header: String(localized: "Recent Searches"), sectionIndexTitle: nil))
        }
        return sections
    }

    /// The car's keyboard, with results as it's typed.
    private func showKeyboardSearch() {
        guard interface != nil, allowsKeyboard else { return }
        let search = KeyboardSearch(car: self)
        keyboardSearch = search
        let template = CPSearchTemplate()
        template.delegate = search
        push(template)
    }

    /// The results for what's typed so far, as rows for the keyboard's list: songs play,
    /// albums and artists open. Each source the filter covers, then the music services.
    func keyboardResults(for term: String) async -> [KeyboardSearch.Result] {
        let found = await searchEverywhere(term, limit: 6)
        guard !Task.isCancelled else { return [] }
        let side = CPListItem.maximumImageSize.height
        let scale = scale
        let player = model.player
        let music = model.yourMusic
        let tracks = found.library?.tracks ?? []
        let localAlbums = found.library?.albums ?? []
        let songs = found.appleMusic.map { PlayPreferences.versions(of: Array($0.songs)) } ?? []
        let albums = found.appleMusic.map { PlayPreferences.versions(of: Array($0.albums)) } ?? []
        let artists = found.appleMusic.map { Array($0.artists) } ?? []
        let counts = ServiceSearchScope.allot(
            [min(tracks.count, 6), min(localAlbums.count, 4), min(songs.count, 6), min(albums.count, 4), min(artists.count, 3), min(found.services.count, 4), found.serviceProblem == nil ? 0 : 1],
            room: CPListTemplate.maximumItemCount
        )
        var results: [KeyboardSearch.Result] = []
        let localTracks = Array(tracks.prefix(counts[0]))
        for (index, track) in localTracks.enumerated() {
            let cover = await CarPlayImages.cover(url: music.artworkURL(track.artwork)?.absoluteString, seed: track.album ?? track.title, side: side, scale: scale)
            results.append(.init(item: CPListItem(text: track.title, detailText: track.artist, image: cover), plays: true) {
                await player.start(.local(localTracks, startingAt: index), from: .songs(term))
            } page: { nil })
        }
        for album in localAlbums.prefix(counts[1]) {
            let cover = await CarPlayImages.cover(url: music.artworkURL(album.artwork)?.absoluteString, seed: album.title, side: side, scale: scale)
            results.append(.init(item: CPListItem(text: album.displayTitle, detailText: album.artist, image: cover, accessoryImage: nil, accessoryType: .disclosureIndicator), plays: false, action: {}) { [weak self] in
                await self?.localAlbumPage(album)
            })
        }
        let catalogSongs = Array(songs.prefix(counts[2]))
        for (index, song) in catalogSongs.enumerated() {
            let cover = await CarPlayImages.cover(song.artwork.map(CoverArt.artwork) ?? .url(nil, seed: song.title), side: side, scale: scale)
            let item = CPListItem(text: song.title, detailText: song.artistName, image: cover)
            item.isExplicitContent = song.contentRating == .explicit
            results.append(.init(item: item, plays: true) {
                await player.start(.songs(catalogSongs, startingAt: index), from: .songs(term))
            } page: { nil })
        }
        for album in albums.prefix(counts[3]) {
            let cover = await CarPlayImages.cover(for: FeedItem(album: album), side: side, scale: scale)
            results.append(.init(item: CPListItem(text: album.title, detailText: album.artistName, image: cover, accessoryImage: nil, accessoryType: .disclosureIndicator), plays: false, action: {}) { [weak self] in
                await self?.appleMusicAlbumPage(album)
            })
        }
        for artist in artists.prefix(counts[4]) {
            let image = if let artwork = artist.artwork {
                await CarPlayImages.circle(await CarPlayImages.cover(.artwork(artwork), side: side, scale: scale))
            } else {
                CarPlayImages.placeholder(symbol: "music.microphone", side: side, scale: scale, round: true)
            }
            results.append(.init(item: CPListItem(text: artist.name, detailText: nil, image: image, accessoryImage: nil, accessoryType: .disclosureIndicator), plays: false, action: {}) { [weak self] in
                await self?.catalogArtistPage(artist)
            })
        }
        let serviceSongs = Array(found.services.prefix(counts[5]))
        for song in serviceSongs {
            let item = CPListItem(text: song.track.title, detailText: serviceDetail(song), image: await serviceCover(song, side: side))
            item.isExplicitContent = song.track.isExplicit
            results.append(.init(item: item, plays: true) { [weak self] in
                await self?.playServiceSong(song, among: serviceSongs, term: term)
            } page: { nil })
        }
        if counts[6] > 0, let problem = found.serviceProblem {
            results.append(.init(item: serviceProblemRow(problem), plays: false, action: {}) { nil })
        }
        return results
    }

    /// A search kept with the phone's recent ones, at the top, as the phone does.
    func rememberSearch(_ term: String) {
        let defaults = UserDefaults.standard
        defaults.set(RecentSearches.adding(term, to: defaults.string(forKey: recentSearchesKey) ?? ""), forKey: recentSearchesKey)
    }

    // MARK: - Results

    /// A search's results, in Music's order: songs, artists, albums, playlists, from each
    /// source the filter covers, then the music services' songs. The search moves back to the
    /// top of the recent ones, as it does on the phone.
    func resultsPage(for term: String) async -> CPListTemplate {
        rememberSearch(term)
        let found = await searchEverywhere(term, limit: 8)
        let sections = resultSections(found, term: term)
        let page = CPListTemplate(title: term, sections: sections)
        page.emptyViewTitleVariants = [
            !found.couldntSearch ? String(localized: "No Results")
                : model.yourMusic.network.isOnline ? String(localized: "Couldn’t Search") : String(localized: "No Connection"),
        ]
        return page
    }

    /// The results as the car's sections, cut to its room so every kind found shows some.
    /// With your library and Apple Music both found, each is one section under its name.
    private func resultSections(_ found: CarSearchFound, term: String) -> [CPListSection] {
        let tracks = found.library?.tracks ?? []
        let localArtists = found.library?.artists ?? []
        let localAlbums = found.library?.albums ?? []
        let songs = found.appleMusic.map { PlayPreferences.versions(of: Array($0.songs)) } ?? []
        let artists = found.appleMusic.map { Array($0.artists) } ?? []
        let albums = found.appleMusic.map { PlayPreferences.versions(of: Array($0.albums)) } ?? []
        let playlists = found.appleMusic.map { Array($0.playlists) } ?? []
        let hasLibrary = !(tracks.isEmpty && localArtists.isEmpty && localAlbums.isEmpty)
        let hasAppleMusic = !(songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty)
        let mixed = hasLibrary && hasAppleMusic
        let counts = ServiceSearchScope.allot(
            [min(tracks.count, 8), min(localArtists.count, 4), min(localAlbums.count, 6),
             min(songs.count, 8), min(artists.count, 4), min(albums.count, 6), min(playlists.count, 4),
             min(found.services.count, 8), found.serviceProblem == nil ? 0 : 1],
            room: CPListTemplate.maximumItemCount,
            sections: mixed ? .max : CPListTemplate.maximumSectionCount
        )

        let library: [(header: String, rows: [CPListItem])] = [
            (String(localized: "Songs"), localSongRows(Array(tracks.prefix(counts[0])), term: term)),
            (String(localized: "Artists"), localArtistRows(Array(localArtists.prefix(counts[1])))),
            (String(localized: "Albums"), localAlbumRows(Array(localAlbums.prefix(counts[2])))),
        ]
        let appleMusic: [(header: String, rows: [CPListItem])] = [
            (String(localized: "Songs"), catalogSongRows(Array(songs.prefix(counts[3])), term: term)),
            (String(localized: "Artists"), catalogArtistRows(Array(artists.prefix(counts[4])))),
            (String(localized: "Albums"), counts[5] > 0 ? albumRows(Array(albums.prefix(counts[5]))) : []),
            (String(localized: "Playlists"), counts[6] > 0 ? playlistRows(Array(playlists.prefix(counts[6]))) : []),
        ]
        var sections: [CPListSection] = []
        if mixed {
            sections.append(CPListSection(items: library.flatMap(\.rows), header: String(localized: "Your Library"), sectionIndexTitle: nil))
            sections.append(CPListSection(items: appleMusic.flatMap(\.rows), header: String(localized: "Apple Music"), sectionIndexTitle: nil))
        } else {
            for part in library + appleMusic where !part.rows.isEmpty {
                sections.append(CPListSection(items: part.rows, header: part.header, sectionIndexTitle: nil))
            }
        }
        var services = serviceSongRows(Array(found.services.prefix(counts[7])), term: term)
        if counts[8] > 0, let problem = found.serviceProblem {
            services.append(serviceProblemRow(problem))
        }
        if !services.isEmpty {
            sections.append(CPListSection(items: services, header: String(localized: "Music Services"), sectionIndexTitle: nil))
        }
        return sections
    }

    // MARK: - Asking

    /// What a search found in every source the filter covers, each asked at once: Apple
    /// Music, your library, and the music services this device can play.
    private func searchEverywhere(_ term: String, limit: Int) async -> CarSearchFound {
        let scope = ServiceSearchScope(model.effectiveSourceSelection, sources: model.playableSources)
        let music = model.yourMusic
        let streaming = model.streaming
        let asksAppleMusic = scope.appleMusic && musicAccess == .authorized && !model.isDemoLaunch
        let services = scope.services(from: streaming.searchable.map(\.address), canPlayHere: streaming.canPlayHere)
        // The library the filter shows, as Library does.
        let shown: LocalLibraryIndex? = scope.library == .off ? nil : music.shown

        async let library = Self.searchLibrary(shown, term, limit: limit)
        async let catalog = Self.searchAppleMusic(asksAppleMusic ? term : nil, limit: limit)
        async let answer = Self.searchServices(streaming, services.isEmpty ? nil : services, term, limit: limit)

        var found = CarSearchFound()
        if let local = await library {
            found.library = (local.tracks.filter { scope.includes($0) && music.isPlayable($0) }, local.albums, local.artists)
        }
        let response = await catalog
        found.appleMusic = response
        found.couldntSearch = asksAppleMusic && response == nil && found.library == nil
        if let answer = await answer {
            // Songs already listed above aren't listed again; one you have plays as yours.
            let listed = Set((found.library?.tracks ?? []).map(\.identity) + (response?.songs ?? []).map { SongIdentity.key(title: $0.title, artistName: $0.artistName) })
            found.services = await Self.foldServiceSongs(answer, order: streaming.serverIDs, listed: listed, index: music.index)
            found.serviceProblem = streaming.serverIDs.lazy.compactMap { answer.problems[$0] }.first
        }
        return found
    }

    @concurrent
    nonisolated private static func searchLibrary(_ index: LocalLibraryIndex?, _ term: String, limit: Int) async -> (tracks: [LocalTrack], albums: [LocalAlbum], artists: [LocalArtist])? {
        index?.search(term, limit: limit)
    }

    /// Nil when Apple Music isn't asked, or couldn't be.
    @concurrent
    nonisolated private static func searchAppleMusic(_ term: String?, limit: Int) async -> MusicCatalogSearchResponse? {
        guard let term else { return nil }
        var request = MusicCatalogSearchRequest(term: term, types: [Song.self, Artist.self, Album.self, Playlist.self])
        request.limit = limit
        return try? await request.response()
    }

    nonisolated private static func searchServices(_ streaming: StreamingCatalog, _ only: Set<CatalogServiceAddress>?, _ term: String, limit: Int) async -> CatalogSearchAnswer? {
        guard let only else { return nil }
        return await streaming.search(term, only: only, limit: limit)
    }

    @concurrent
    nonisolated private static func foldServiceSongs(_ answer: CatalogSearchAnswer, order: [String], listed: Set<String>, index: LocalLibraryIndex) async -> [ServiceSearchScope.Song<LocalTrack>] {
        ServiceSearchScope.songs(answer, order: order, listedKeys: listed) { serverID, songID in
            index.track(id: LocalTrack.id(for: .server(serverID: serverID, songID: songID)))
        }
    }

    // MARK: - Rows

    private func localSongRows(_ tracks: [LocalTrack], term: String) -> [CPListItem] {
        let music = model.yourMusic
        let player = model.player
        let context = PlayContext.songs(term)
        let (side, scale) = (CPListItem.maximumImageSize.height, scale)
        let standIn = CarPlayImages.placeholder(symbol: "music.note", side: side, scale: scale)
        let rows = tracks.enumerated().map { index, track in
            let row = CPListItem(text: track.title, detailText: track.artist, image: standIn)
            mark(row) { [weak self] in self?.isPlayingTrack(track.id) ?? false }
            row.handler = { [weak self] _, completion in
                self?.play({ await player.start(.local(tracks, startingAt: index), from: context) }, completion: completion) ?? completion()
            }
            return row
        }
        fillImages(rows) { index in
            let track = tracks[index]
            return await CarPlayImages.cover(url: music.artworkURL(track.artwork)?.absoluteString, seed: track.album ?? track.title, side: side, scale: scale)
        }
        return rows
    }

    private func localArtistRows(_ artists: [LocalArtist]) -> [CPListItem] {
        let music = model.yourMusic
        let (side, scale) = (CPListItem.maximumImageSize.height, scale)
        let standIn = CarPlayImages.placeholder(symbol: "music.microphone", side: side, scale: scale, round: true)
        let rows = artists.map { artist in
            let row = CPListItem(text: artist.name, detailText: nil, image: standIn, accessoryImage: nil, accessoryType: .disclosureIndicator)
            row.handler = { [weak self] _, completion in
                self?.open({ await self?.localArtistPage(artist) }, then: completion) ?? completion()
            }
            return row
        }
        fillImages(rows) { index in
            guard let picture = music.artistPicture(for: artists[index]) else { return nil }
            return await CarPlayImages.circle(await CarPlayImages.cover(picture, side: side, scale: scale))
        }
        return rows
    }

    private func localAlbumRows(_ albums: [LocalAlbum]) -> [CPListItem] {
        let music = model.yourMusic
        let (side, scale) = (CPListItem.maximumImageSize.height, scale)
        let standIn = CarPlayImages.placeholder(symbol: "square.stack", side: side, scale: scale)
        let rows = albums.map { album in
            let row = CPListItem(text: album.displayTitle, detailText: album.artist, image: standIn, accessoryImage: nil, accessoryType: .disclosureIndicator)
            row.handler = { [weak self] _, completion in
                self?.open({ await self?.localAlbumPage(album) }, then: completion) ?? completion()
            }
            return row
        }
        fillImages(rows) { index in
            await CarPlayImages.cover(url: music.artworkURL(albums[index].artwork)?.absoluteString, seed: albums[index].title, side: side, scale: scale)
        }
        return rows
    }

    private func catalogSongRows(_ songs: [Song], term: String) -> [CPListItem] {
        let player = model.player
        let context = PlayContext.songs(term)
        let (side, scale) = (CPListItem.maximumImageSize.height, scale)
        let standIn = CarPlayImages.placeholder(symbol: "music.note", side: side, scale: scale)
        let rows = songs.enumerated().map { index, song in
            let row = CPListItem(text: song.title, detailText: song.artistName, image: standIn)
            row.isExplicitContent = song.contentRating == .explicit
            mark(row) { [weak self] in self?.isPlayingSong(song.id) ?? false }
            row.handler = { [weak self] _, completion in
                self?.play({ await player.start(.songs(songs, startingAt: index), from: context) }, completion: completion) ?? completion()
            }
            return row
        }
        fillImages(rows) { index in
            let song = songs[index]
            let art = song.artwork.map(CoverArt.artwork) ?? .url(nil, seed: song.albumTitle ?? song.title)
            return await CarPlayImages.cover(art, side: side, scale: scale)
        }
        return rows
    }

    private func catalogArtistRows(_ artists: [Artist]) -> [CPListItem] {
        let (side, scale) = (CPListItem.maximumImageSize.height, scale)
        let standIn = CarPlayImages.placeholder(symbol: "music.microphone", side: side, scale: scale, round: true)
        let rows = artists.map { artist in
            let row = CPListItem(text: artist.name, detailText: nil, image: standIn, accessoryImage: nil, accessoryType: .disclosureIndicator)
            row.handler = { [weak self] _, completion in
                self?.open({ await self?.catalogArtistPage(artist) }, then: completion) ?? completion()
            }
            return row
        }
        fillImages(rows) { index in
            guard let artwork = artists[index].artwork else { return nil }
            return await CarPlayImages.circle(await CarPlayImages.cover(.artwork(artwork), side: side, scale: scale))
        }
        return rows
    }

    /// The services' songs, each saying which service it's from; a song you have plays as
    /// yours.
    private func serviceSongRows(_ songs: [ServiceSearchScope.Song<LocalTrack>], term: String) -> [CPListItem] {
        let side = CPListItem.maximumImageSize.height
        let standIn = CarPlayImages.placeholder(symbol: "music.note", side: side, scale: scale)
        let rows = songs.map { song in
            let row = CPListItem(text: song.track.title, detailText: serviceDetail(song), image: standIn)
            row.isExplicitContent = song.track.isExplicit
            mark(row) { [weak self] in self?.isPlayingServiceSong(song) ?? false }
            row.handler = { [weak self] _, completion in
                self?.play({ [weak self] in await self?.playServiceSong(song, among: songs, term: term) }, completion: completion) ?? completion()
            }
            return row
        }
        fillImages(rows) { [weak self] index in
            await self?.serviceCover(songs[index], side: side)
        }
        return rows
    }

    /// Why the services' songs aren't all here, in one calm row that does nothing.
    private func serviceProblemRow(_ problem: CatalogUnavailable) -> CPListItem {
        let row = CPListItem(text: problem.message, detailText: nil, image: CarPlayImages.symbol("waveform", side: CPListItem.maximumImageSize.height, scale: scale))
        row.handler = { _, completion in completion() }
        return row
    }

    /// The artist, then the service the song comes from, so the driver knows where it plays
    /// from. Your own copy says only the artist.
    private func serviceDetail(_ song: ServiceSearchScope.Song<LocalTrack>) -> String {
        if let owned = song.owned { return owned.artist }
        let service = model.streaming.service(CatalogServiceAddress(serverID: song.serverID, serviceID: song.track.serviceID))?.name
        return [song.track.artistLine, service].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    private func serviceCover(_ song: ServiceSearchScope.Song<LocalTrack>, side: CGFloat) async -> UIImage {
        let music = model.yourMusic
        if let owned = song.owned {
            return await CarPlayImages.cover(url: music.artworkURL(owned.artwork)?.absoluteString, seed: owned.album ?? owned.title, side: side, scale: scale)
        }
        return await CarPlayImages.cover(music.catalogCover(song.track.artworkID, on: song.serverID, seed: song.track.album ?? song.track.title), side: side, scale: scale)
    }

    /// Plays the songs found on the chosen song's server, from it, as the phone does: all
    /// yours plays from your library; any service's song takes the queue through the relay.
    private func playServiceSong(_ song: ServiceSearchScope.Song<LocalTrack>, among songs: [ServiceSearchScope.Song<LocalTrack>], term: String) async {
        let chosen = songs.filter { $0.serverID == song.serverID }
        guard let start = chosen.firstIndex(where: { $0.track.ref == song.track.ref }) else { return }
        let player = model.player
        if chosen.allSatisfy({ $0.owned != nil }), let owned = song.owned {
            let tracks = chosen.compactMap(\.owned)
            await player.start(.local(tracks, startingAt: tracks.firstIndex(of: owned) ?? 0), from: .songs(term))
            return
        }
        guard model.streaming.canPlayHere(song.serverID) else {
            player.problem = .failed(String(localized: "This device can't play music services from your server."))
            return
        }
        let queue = model.yourMusic.relayQueue(chosen.map(\.track), startingAt: start, on: song.serverID, context: TracksideSpeaker.Context(kind: .search, name: term))
        await player.start(.relay(queue), from: .songs(term))
    }

    /// Whether the song playing through the relay is this service's song, by what it's called.
    private func isPlayingServiceSong(_ song: ServiceSearchScope.Song<LocalTrack>) -> Bool {
        if let owned = song.owned { return isPlayingTrack(owned.id) }
        guard model.player.playsThroughRelay, let current = model.player.current, current.local == nil else { return false }
        return current.title == song.track.title && current.artistName == song.track.artistLine
    }

    /// An artist from Apple Music: their picture, Play and Shuffle their top songs, the songs
    /// numbered, then their albums.
    func catalogArtistPage(_ artist: Artist) async -> CPListTemplate {
        let player = model.player
        let detailed = (try? await artist.with([.topSongs, .albums])) ?? artist
        let songs = PlayPreferences.versions(of: Array(detailed.topSongs ?? []))
        let albums = PlayPreferences.versions(of: Array(detailed.albums ?? [])).prefix(12)
        let context = PlayContext(kind: .artist, title: artist.name)
        let side = Self.headerThumbnailSide
        let header = detailsHeader(
            cover: CarPlayImages.placeholder(symbol: "music.microphone", side: side, scale: scale),
            title: artist.name,
            subtitle: nil,
            playback: HeaderPlayback(
                isOn: { [weak self] in self?.isPlaying(artist.name) ?? false },
                play: { await player.start(.songs(songs), from: context) },
                shuffle: songs.isEmpty ? nil : { await player.start(.songs(songs), from: context, shuffled: true) }
            )
        )
        let scale = scale
        if let artwork = artist.artwork {
            // Square: the car frames a header's picture in a rounded square of its own.
            fillThumbnail(header) { await CarPlayImages.cover(.artwork(artwork), side: side, scale: scale) }
        }
        let songRows = songs.prefix(10).enumerated().map { index, song in
            let row = numberedRow(index + 1, title: song.title, detail: song.albumTitle)
            row.isExplicitContent = song.contentRating == .explicit
            mark(row) { [weak self] in self?.isPlayingSong(song.id) ?? false }
            row.handler = { [weak self] _, completion in
                self?.play({ await player.start(.songs(songs, startingAt: index), from: context) }, completion: completion) ?? completion()
            }
            return row
        }
        let albumRows = albumRows(Array(albums)) { album in album.releaseDate.map { String(Calendar.current.component(.year, from: $0)) } }
        return detailPage(header, [
            CPListSection(items: songRows, header: String(localized: "Top Songs"), sectionIndexTitle: nil),
            CPListSection(items: albumRows, header: String(localized: "Albums"), sectionIndexTitle: nil),
        ], empty: String(localized: "No Songs"))
    }
}

/// What a search found in each source the filter covers.
private struct CarSearchFound {
    var library: (tracks: [LocalTrack], albums: [LocalAlbum], artists: [LocalArtist])?
    /// Nil when Apple Music wasn't asked, or couldn't be.
    var appleMusic: MusicCatalogSearchResponse?
    var services: [ServiceSearchScope.Song<LocalTrack>] = []
    /// Why a server's services weren't searched, the first in the servers' order.
    var serviceProblem: CatalogUnavailable?
    /// Apple Music was all there was to ask, and couldn't be asked.
    var couldntSearch = false
}

/// The car's keyboard search: results as the driver types, a moment after they stop, and a
/// tap on one plays it or opens it.
@MainActor
final class KeyboardSearch: NSObject, CPSearchTemplateDelegate {
    struct Result {
        let item: CPListItem
        /// Whether a tap plays it, rather than opening its page.
        let plays: Bool
        let action: () async -> Void
        let page: () async -> CPListTemplate?
    }

    private weak var car: CarPlaySceneDelegate?
    private var term = ""
    private var results: [ObjectIdentifier: Result] = [:]
    private var running: Task<Void, Never>?
    /// The car asks for every letter typed; each one is answered with the newest results.
    private var waiting: [([CPListItem]) -> Void] = []

    init(car: CarPlaySceneDelegate) {
        self.car = car
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String, completionHandler: @escaping ([CPListItem]) -> Void) {
        term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        waiting.append(completionHandler)
        running?.cancel()
        let term = term
        running = Task { [weak self] in
            // Waits out the typing, so a long name isn't searched for a letter at a time.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            let found = term.isEmpty ? [] : await car?.keyboardResults(for: term) ?? []
            guard !Task.isCancelled else { return }
            results = Dictionary(found.map { (ObjectIdentifier($0.item), $0) }, uniquingKeysWith: { first, _ in first })
            let answer = found.map(\.item)
            let handlers = waiting
            waiting = []
            handlers.forEach { $0(answer) }
        }
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem, completionHandler: @escaping () -> Void) {
        guard let car, let result = results[ObjectIdentifier(item)] else { return completionHandler() }
        car.rememberSearch(term)
        if result.plays {
            car.play(result.action, completion: completionHandler)
        } else {
            car.open(result.page, then: completionHandler)
        }
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        guard let car, !term.isEmpty else { return }
        let term = term
        car.open({ [weak car] in await car?.resultsPage(for: term) }, then: {})
    }
}
