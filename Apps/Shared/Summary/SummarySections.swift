import SwiftUI
import TracksCore

/// Summary's sections from Highlights down, in one order for the iPhone's page and the Mac's
/// dashboard. Each platform sizes them its own way: the Mac pairs cards once its window is
/// wide enough and gives albums a grid, the iPhone keeps one column and a shelf.
struct SummarySections: View {
    let summary: StatsSummary
    /// Opens a full chart from a section's title.
    let showChart: (ChartKind) -> Void
    #if os(macOS)
    let room: SummaryRoom
    /// Three albums to a row, or four once the card is wide enough to keep them a good size.
    @Binding var albumColumns: Int
    #endif
    @Environment(\.openPlayRoute) private var openPlayRoute

    var body: some View {
        highlights

        if !summary.topArtists.isEmpty {
            SummarySection("Top Artists", action: { showChart(.artists) }) {
                #if os(macOS)
                TopArtistsShelf(artists: summary.topArtists, artworkSize: 110)
                #else
                TopArtistsShelf(artists: summary.topArtists)
                #endif
            }
            .id("artists")
        }

        charts

        NewFavoritesSection(summary: summary, limit: Self.favorites)
        GenresSection(summary: summary)

        SummarySection("Listening Rhythm") {
            VStack(spacing: Design.Card.spacing) {
                rhythm
                RhythmDetailsRow(summary: summary)
            }
        }
        .id("rhythm")

        TrendsSection(summary: summary)
        VarietySection(summary: summary)
        RecordsSection(summary: summary, columns: Self.recordColumns)

        Text("Listening time is estimated from when each song started.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }

    #if os(macOS)
    private static let highlightLimit = 6
    private static let favorites = 6
    private static let recordColumns = 3
    #else
    private static let highlightLimit = 3
    private static let favorites = 5
    private static let recordColumns = 2
    #endif

    /// Up to six highlights on the Mac, in two panels side by side once there are four or more;
    /// three on the iPhone.
    @ViewBuilder
    private var highlights: some View {
        let shown = Array(summary.summaryHighlights.prefix(Self.highlightLimit))
        if !shown.isEmpty {
            let hasMore = summary.insights.count > shown.count
            SummarySection("Highlights", action: hasMore ? { openPlayRoute(.stats(.highlights(summary.range, periodOffset: summary.periodOffset))) } : nil) {
                if shown.count >= 4 {
                    let half = (shown.count + 1) / 2
                    CardPair {
                        HighlightsCard(insights: Array(shown.prefix(half)))
                        HighlightsCard(insights: Array(shown.dropFirst(half)))
                    }
                } else {
                    HighlightsCard(insights: shown)
                }
            }
            .id("highlights")
        }
    }

    // MARK: - Top Songs and Albums

    #if os(macOS)
    @ViewBuilder
    private var charts: some View {
        if room.pairsCharts {
            HStack(alignment: .top, spacing: Design.Card.spacing) {
                songs.frame(minWidth: 420)
                albums.frame(minWidth: 420)
            }
        } else {
            VStack(alignment: .leading, spacing: Design.Card.sectionSpacing) {
                songs
                albums
            }
        }
    }

    private var songs: some View {
        SummarySection("Top Songs", action: { showChart(.songs) }) {
            // Eight beside four albums across, so the two cards end together.
            TopSongsCard(songs: summary.topSongs, limit: albumColumns == 4 ? 8 : 6)
        }
    }

    private var albums: some View {
        SummarySection("Top Albums", action: { showChart(.albums) }) {
            Card {
                // Two whole rows, three across or four in a wide window, never a row with gaps.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: albumColumns), spacing: 14) {
                    ForEach(summary.topAlbums.prefix(albumColumns * 2)) { album in
                        NavigationLink(value: Route.album(album.id)) {
                            VStack(alignment: .leading, spacing: 5) {
                                ArtworkView(url: album.artworkURL, seed: album.title, size: nil)
                                    .aspectRatio(1, contentMode: .fit)
                                Text(album.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(album.artistName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onGeometryChange(for: Int.self) { $0.size.width >= 600 ? 4 : 3 } action: {
                    albumColumns = $0
                }
            }
        }
    }

    @ViewBuilder
    private var rhythm: some View {
        let layout = room.pairsRhythm
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Design.Card.spacing))
            : AnyLayout(VStackLayout(spacing: Design.Card.spacing))
        layout {
            Card { ListeningClockCard(hourly: summary.hourly) }
                .frame(width: room.pairsRhythm ? 320 : nil)
            Card { YourWeekCard(summary: summary, fillsHeight: true) }
        }
    }
    #else
    @ViewBuilder
    private var charts: some View {
        if !summary.topSongs.isEmpty {
            SummarySection("Top Songs", action: { showChart(.songs) }) {
                TopSongsCard(songs: summary.topSongs)
            }
            .id("songs")
        }

        if !summary.topAlbums.isEmpty {
            SummarySection("Top Albums", action: { showChart(.albums) }) {
                TopAlbumsShelf(albums: summary.topAlbums)
            }
            .id("albums")
        }
    }

    private var rhythm: some View {
        CardPair {
            Card { ListeningClockCard(hourly: summary.hourly) }
            Card { YourWeekCard(summary: summary, fillsHeight: false) }
        }
    }
    #endif
}

#if os(macOS)
/// The Mac dashboard's width, as the arrangements it picks. Kept as the arrangements alone, so
/// a resize redraws the dashboard only when one changes.
nonisolated struct SummaryRoom: Equatable {
    let isWide: Bool
    let pairsCharts: Bool
    let pairsRhythm: Bool

    init(width: CGFloat) {
        isWide = width >= 836
        pairsCharts = width >= 856
        pairsRhythm = width >= 760
    }
}
#endif

/// When in the week the listening happened: each day by hour once there's enough to fill the
/// grid, otherwise the days alone.
struct YourWeekCard: View {
    let summary: StatsSummary
    /// Grows to the height of the card beside it.
    let fillsHeight: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardLabel(title: "Your Week", systemImage: "calendar")
            if summary.heatMapIsInformative {
                HeatMapChart(cells: summary.heatMap, fillsHeight: fillsHeight)
            } else {
                WeekdayChart(weekdays: summary.weekdays, height: fillsHeight ? nil : 140)
            }
            if let cell = summary.busiestCell {
                Text("Busiest around \(Format.hour(cell.hour)) on \(Calendar.current.weekdaySymbols[cell.weekday - 1])s.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DayTypeFootnotes(summary: summary, keysWeekdayChart: !summary.heatMapIsInformative)
        }
    }
}
