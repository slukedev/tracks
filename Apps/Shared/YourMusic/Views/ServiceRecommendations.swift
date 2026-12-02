import SwiftUI
import TracksCore

/// The music services' own picks on Play: a shelf for each of their rows, titled as the
/// server titles it, with the service it's from. Asked for when Play shows and kept for a
/// while; nothing shows until there are some, and only from the servers the source filter
/// lets through.
struct ServiceRecommendationShelves: View {
    /// Recently Played's albums, which the picks don't repeat.
    let recent: [LocalAlbum]
    @Environment(AppModel.self) private var model

    var body: some View {
        let streaming = model.streaming
        let selection = model.effectiveSourceSelection
        let recentKeys = Set(recent.map { RecommendationShelf.albumKey(title: $0.title, artist: $0.artist) })
        let rows = RecommendationShelf.shown(streaming.recommendationShelves { selection.includes(.server($0)) }, recent: recentKeys)
        Group {
            ForEach(rows) { row in
                RecommendationShelfRow(row: row)
            }
        }
        // Again as servers with services come and go; each server's picks are kept a while.
        .task(id: streaming.serverIDs) {
            await streaming.loadRecommendations()
        }
    }
}

/// One of a service's rows: a song or station plays at once, the rest open their page.
private struct RecommendationShelfRow: View {
    let row: RecommendationShelf

    @Environment(AppModel.self) private var model
    @Environment(YourMusic.self) private var music

    var body: some View {
        Shelf(title: row.shelf.title, items: row.shelf.items) {
            Label {
                Text(verbatim: row.service.name)
            } icon: {
                ServiceGlyph(logoKey: row.service.logoKey ?? "")
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } tile: { pick in
            tile(pick)
        }
    }

    @ViewBuilder
    private func tile(_ pick: TracksideCatalogPick) -> some View {
        switch pick {
        case .track(let track):
            Button {
                play(from: track)
            } label: {
                PickLabel(title: track.title, subtitle: track.artistLine, cover: cover(of: pick))
            }
            .buttonStyle(.pressable)
            .disabled(!track.isPlayable)
            .contextMenu { CatalogTrackMenu(track: track, serverID: row.serverID, title: row.shelf.title) }
        case .radio(let radio):
            Button {
                play(radio)
            } label: {
                PickLabel(title: radio.name, subtitle: String(localized: "Station"), cover: cover(of: pick))
            }
            .buttonStyle(.pressable)
        case .album(let album):
            CatalogCollectionTile(route: .album(album, on: row.serverID))
        case .playlist(let playlist):
            CatalogCollectionTile(route: .playlist(playlist, on: row.serverID))
        case .artist(let artist):
            NavigationLink(value: PlayRoute.catalog(.artist(artist, on: row.serverID))) {
                TileLabel(title: artist.name, subtitle: String(localized: "Artist")) { side in
                    ArtistPicture(cover: artist.artworkID.map { music.catalogCover($0, on: row.serverID, seed: artist.name) }, name: artist.name, size: side)
                }
            }
            .buttonStyle(.pressable)
        }
    }

    private func cover(of pick: TracksideCatalogPick) -> CoverArt {
        music.catalogCover(pick.artworkID, on: row.serverID, seed: pick.name)
    }

    /// The row's songs from the one tapped, the rest of its songs after it.
    private func play(from track: TracksideCatalogTrack) {
        let tracks = row.shelf.items.compactMap { pick -> TracksideCatalogTrack? in
            if case .track(let track) = pick, track.isPlayable { return track }
            return nil
        }
        let start = tracks.firstIndex { $0.ref == track.ref } ?? 0
        let context = TracksideSpeaker.Context(kind: .catalog, name: row.shelf.title)
        model.playThroughRelay(music.relayQueue(tracks, startingAt: start, on: row.serverID, context: context), from: .songs(row.shelf.title))
    }

    /// A station plays as the one item of the relay's queue; the service carries it on.
    private func play(_ radio: TracksideCatalogRadio) {
        let station = TracksideCatalogTrack(ref: radio.ref, serviceID: radio.serviceID, title: radio.name, artworkID: radio.artworkID)
        let context = TracksideSpeaker.Context(kind: .station, name: radio.name)
        model.playThroughRelay(music.relayQueue([station], startingAt: 0, on: row.serverID, context: context), from: PlayContext(kind: .station, title: radio.name))
    }
}

/// A song or station's square cover and name on a shelf of picks.
private struct PickLabel: View {
    let title: String
    let subtitle: String
    let cover: CoverArt

    var body: some View {
        TileLabel(title: title, subtitle: subtitle.isEmpty ? nil : subtitle) { side in
            CoverImage(cover: cover, size: side)
        }
    }
}
