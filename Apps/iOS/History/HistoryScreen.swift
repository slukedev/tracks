import SwiftUI
import SwiftData
import TracksCore

/// Every play, newest first and grouped by day, or in another order from the menu.
///
/// Reads a page of plays at a time, and the next page as the end of the list scrolls into
/// view, so opening History costs the same however long the history is. Select picks several
/// plays to queue or delete; a delete leaves the list at once and can be undone for a moment.
struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var filter: HistoryFilter = LaunchScene.historyFilter.flatMap(HistoryFilter.init(rawValue:)) ?? .all
    @AppStorage(HistorySort.storageKey) private var sort = HistorySort.played
    @State private var limit = HistoryPage.size
    @State private var pendingDelete: Capture?
    @State private var isScrobbling = false
    @State private var editMode = LaunchScene.historySelects ? EditMode.active : .inactive
    @State private var selection = Set<PersistentIdentifier>()
    /// Made once the store is there to delete from.
    @State private var deletes: HistoryDeleteSession?
    @AccessibilityFocusState private var isUndoFocused: Bool
    /// Written last when Settings connects or disconnects Last.fm, so the rows follow it.
    @AppStorage(LastFMSessionStore.usernameDefaultsKey, store: CaptureSettings.sharedDefaults)
    private var lastFMUsername: String?
    private var sources = SourceScopeSetting()

    var body: some View {
        list
            .environment(\.editMode, $editMode)
            .sourceScopeSubtitle(sources.scope)
            .tabRoot("History", showsSettings: !editMode.isEditing) {
                if editMode.isEditing {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Done", role: .confirm) { endSelecting() }
                    }
                } else {
                    ToolbarItem(placement: .primaryAction) { optionsMenu }
                        .visibilityPriority(.high)
                    ToolbarItem(placement: .primaryAction) {
                        Button("Select") { withAnimation(motion) { editMode = .active } }
                    }
                }
            }
            .toolbar {
                if editMode.isEditing {
                    selectionBar
                }
            }
            .toolbar(editMode.isEditing ? .hidden : .automatic, for: .tabBar)
            .safeAreaInset(edge: .bottom) {
                if let deletes, deletes.canUndo, !editMode.isEditing {
                    UndoDeleteBar(count: deletes.count, includesScrobbled: deletes.includesScrobbled) {
                        withAnimation(motion) { deletes.undo() }
                    }
                    .accessibilityFocused($isUndoFocused)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(motion, value: deletes?.deletion.generation)
            .deleteConfirmation(for: $pendingDelete, delete: { delete([$0]) })
            .alert(
                "Couldn't Delete",
                isPresented: Binding(get: { deletes?.failedCount != nil }, set: { if !$0 { deletes?.failedCount = nil } }),
                actions: { Button("OK") {} },
                message: { Text(Self.failure(deletes?.failedCount ?? 0)) }
            )
            // A different filter or order starts again from the top.
            .onChange(of: filter) { limit = HistoryPage.size }
            .onChange(of: sort) { limit = HistoryPage.size }
            .onChange(of: sources.scope) { limit = HistoryPage.size }
            .onChange(of: lastFMUsername, initial: true) {
                isScrobbling = LastFMSessionStore.current != nil
            }
            .onAppear {
                guard deletes == nil, let store = model.store else { return }
                let capture = model.capture
                // Plays held back from Last.fm while undoable go once they're back.
                deletes = HistoryDeleteSession(store: store, released: { capture?.sendScrobbles() })
                showLaunchState(in: store)
            }
            // Control Center, a call's banner or the app switcher leave the offer up; only
            // the background, where the app may be quit, ends it.
            .onChange(of: scenePhase) { deletes?.appChanged(to: HistoryDeleteSession.AppState(scenePhase)) }
            .onDisappear { deletes?.commit() }
    }

    @ViewBuilder
    private var list: some View {
        let options = HistoryListOptions(
            filter: filter,
            sort: sort,
            source: sources.scope,
            limit: limit,
            isScrobbling: isScrobbling,
            canDelete: canDelete,
            pending: deletes?.deletion.pending ?? [],
            deletions: deletes?.deletion.generation ?? 0
        )
        if sort.isByDay {
            DatedHistory(options: options, selection: $selection, pendingDelete: $pendingDelete, loadMore: loadMore)
        } else {
            SortedHistory(options: options, selection: $selection, pendingDelete: $pendingDelete, loadMore: loadMore)
        }
    }

    /// `-TracksHistoryUndo` and `-TracksHistorySelect`, for screenshots.
    private func showLaunchState(in store: TracksStore) {
        let newest = LaunchScene.historySelects ? 2 : LaunchScene.historyUndo ?? 0
        guard newest > 0 else { return }
        var descriptor = FetchDescriptor<Capture>(sortBy: sort.descriptors)
        descriptor.fetchLimit = newest
        let plays = (try? store.context.fetch(descriptor)) ?? []
        let ids = Set(plays.map(\.persistentModelID))
        if LaunchScene.historySelects {
            selection = ids
        } else {
            // Sample plays are never scrobbled: one is, here, to show the Last.fm note.
            if model.isShowingSampleData, let first = plays.first {
                first.scrobbledAt = first.capturedAt
            }
            delete(ids)
        }
    }

    private func loadMore() {
        limit += HistoryPage.size
    }

    /// Sample data isn't yours to delete.
    private var canDelete: Bool {
        !model.isShowingSampleData
    }

    private var motion: Animation? {
        Design.Motion.reduced(.snappy, reduceMotion: reduceMotion)
    }

    private var isFiltered: Bool {
        filter != .all || sources.scope != .all
    }

    /// The chosen order shows its direction under its name ("Title", "A to Z"), which
    /// VoiceOver reads too: a menu doesn't say which item is selected.
    private var optionsMenu: some View {
        Menu("Sort and Filter", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
            Section("Sort By") {
                ForEach(HistorySort.Field.allCases, id: \.self) { field in
                    let isChosen = field == sort.field
                    Button {
                        sort = sort.choosing(field)
                    } label: {
                        if isChosen {
                            Label(field.title, systemImage: sort.order == field.firstOrder ? "chevron.down" : "chevron.up")
                            Text(field.direction(sort.order))
                        } else {
                            Text(field.title)
                        }
                    }
                    .accessibilityLabel(isChosen ? Text("Sorted by \(Text(field.title)), \(Text(field.direction(sort.order)))") : Text(field.title))
                    .accessibilityHint(isChosen ? Text("Reverses the order.") : Text(""))
                }
            }
            Picker("Show", selection: $filter) {
                ForEach(HistoryFilter.allCases) { filter in
                    Label(filter.title, systemImage: filter.symbol).tag(filter)
                }
            }
            if sources.isOffered {
                Section("Music") {
                    Picker("Music", selection: sources.selection) {
                        ForEach(sources.offered) { scope in
                            Label(scope.title, systemImage: scope.symbol).tag(scope)
                        }
                    }
                }
            }
        }
        .menuActionDismissBehavior(.disabled)
    }

    /// Delete at the trailing end, as in Mail; queueing them in a menu at the leading end.
    @ToolbarContentBuilder
    private var selectionBar: some ToolbarContent {
        ToolbarItem(placement: .bottomBar) {
            SelectionPlayMenu(ids: selection, sort: sort)
        }
        if canDelete {
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    delete(selection)
                    endSelecting()
                }
                .disabled(selection.isEmpty)
            }
        }
    }

    private func endSelecting() {
        withAnimation(motion) {
            editMode = .inactive
            selection.removeAll()
        }
    }

    /// Takes the plays out of the list now; the store loses them once Undo has gone.
    private func delete(_ ids: Set<PersistentIdentifier>) {
        guard let deletes, !ids.isEmpty else { return }
        let generation = deletes.deletion.generation
        withAnimation(motion) {
            deletes.delete(ids, undoFor: .seconds(voiceOverEnabled ? 20 : 8))
        }
        guard deletes.deletion.generation != generation, deletes.canUndo else { return }
        AccessibilityNotification.Announcement(AttributedString(localized: "^[\(deletes.count) play](inflect: true) deleted. Undo is at the bottom of the screen.")).post()
        // Once the bar is there to take it.
        Task { @MainActor in isUndoFocused = true }
    }

    private static func failure(_ count: Int) -> LocalizedStringResource {
        count == 1
            ? "This play couldn't be deleted, so it's still in History."
            : "These \(count) plays couldn't be deleted, so they're still in History."
    }
}

extension HistoryDeleteSession.AppState {
    init(_ phase: ScenePhase) {
        self = switch phase {
        case .active: .active
        case .background: .background
        default: .inactive
        }
    }
}

/// Play, Play Next and Play Last for the selected plays, in the list's order.
private struct SelectionPlayMenu: View {
    let ids: Set<PersistentIdentifier>
    let sort: HistorySort
    @Environment(\.modelContext) private var context
    private var playback = CapturePlayback()

    init(ids: Set<PersistentIdentifier>, sort: HistorySort) {
        self.ids = ids
        self.sort = sort
    }

    var body: some View {
        Menu("Play", systemImage: "play") {
            Button("Play", systemImage: "play") { playback.play(captures) }
            if playback.canQueue {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { playback.enqueue(captures, next: true) }
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { playback.enqueue(captures, next: false) }
            }
        }
        .disabled(ids.isEmpty)
    }

    /// Read from the store when acted on, in the order the list shows them.
    private var captures: [Capture] {
        let chosen = Array(ids)
        let found = (try? context.fetch(FetchDescriptor<Capture>(
            predicate: #Predicate { chosen.contains($0.persistentModelID) },
            sortBy: sort.descriptors
        ))) ?? []
        return playback.canPlay(found) ? found : []
    }
}

/// "3 Plays Deleted" and Undo, floating over the foot of the list while the delete can still
/// be taken back.
private struct UndoDeleteBar: View {
    let count: Int
    /// Deleting here doesn't take them off Last.fm, which the single delete's dialog says too.
    let includesScrobbled: Bool
    let undo: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Half the bar's least height: a capsule on one line, rounded corners once it grows.
    private static let cornerRadius = (Design.Control.minimumTarget + Design.Spacing.small) / 2

    var body: some View {
        HStack(spacing: Design.Spacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(count) Play](inflect: true) Deleted")
                    .font(.subheadline)
                if includesScrobbled {
                    Text("Scrobbles already sent stay on Last.fm.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Whole at the largest sizes, where a line holds a word or two.
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", action: undo)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, Design.Spacing.large)
        .padding(.vertical, Design.Spacing.small)
        .frame(minHeight: Design.Control.minimumTarget + Design.Spacing.small)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cornerRadius))
        .padding(.horizontal, Design.Margin.page)
        .padding(.bottom, Design.Spacing.small)
        .accessibilityElement(children: .contain)
    }
}

extension HistorySort {
    static let storageKey = "HistorySort"
}

extension HistorySort.Field {
    var title: LocalizedStringKey {
        switch self {
        case .played: "Date Played"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .source: "Source"
        }
    }

    /// Which way `order` runs, in the field's own words.
    func direction(_ order: SortOrder) -> LocalizedStringKey {
        switch (self, order) {
        case (.played, .reverse): "Newest First"
        case (.played, .forward): "Oldest First"
        case (.source, .forward): "Ascending"
        case (.source, .reverse): "Descending"
        case (_, .forward): "A to Z"
        case (_, .reverse): "Z to A"
        }
    }
}

/// What a history list shows, the same whichever way it reads its plays.
private struct HistoryListOptions {
    var filter: HistoryFilter
    var sort: HistorySort
    var source: SourceScope
    var limit: Int
    var isScrobbling: Bool
    var canDelete: Bool
    /// Plays waiting on Undo, left out of the list.
    var pending: Set<PersistentIdentifier>
    var deletions: Int

    var descriptor: FetchDescriptor<Capture> {
        filter.descriptor(sortBy: sort.descriptors, source: source, limit: limit)
    }
}

/// Newest or oldest first, read by a query: the store's date index makes a page cheap, and a
/// song that just finished slides in at the top.
private struct DatedHistory: View {
    let options: HistoryListOptions
    @Binding var selection: Set<PersistentIdentifier>
    @Binding var pendingDelete: Capture?
    let loadMore: () -> Void
    @Query private var captures: [Capture]

    init(options: HistoryListOptions, selection: Binding<Set<PersistentIdentifier>>, pendingDelete: Binding<Capture?>, loadMore: @escaping () -> Void) {
        self.options = options
        _selection = selection
        _pendingDelete = pendingDelete
        self.loadMore = loadMore
        _captures = Query(options.descriptor, animation: .default)
    }

    var body: some View {
        HistoryList(captures: captures, isLoaded: true, revision: 0, options: options, selection: $selection, pendingDelete: $pendingDelete, loadMore: loadMore)
    }
}

/// By title, artist, album or source, which the store has no index for: each page is sorted
/// and read off the main actor, so a long history never holds up scrolling.
private struct SortedHistory: View {
    let options: HistoryListOptions
    @Binding var selection: Set<PersistentIdentifier>
    @Binding var pendingDelete: Capture?
    let loadMore: () -> Void
    @Environment(\.modelContext) private var context
    @State private var captures: [Capture] = []
    @State private var loads = 0
    @State private var storeChanges = 0

    private struct LoadKey: Equatable {
        var filter: HistoryFilter
        var sort: HistorySort
        var source: SourceScope
        var limit: Int
        var storeChanges: Int
    }

    var body: some View {
        HistoryList(captures: captures, isLoaded: loads > 0, revision: loads, options: options, selection: $selection, pendingDelete: $pendingDelete, loadMore: loadMore)
            .onStoreChange(of: context) { storeChanges += 1 }
            .task(id: LoadKey(filter: options.filter, sort: options.sort, source: options.source, limit: options.limit, storeChanges: storeChanges)) {
                guard let ids = try? await HistoryPages.identifiers(options.descriptor, in: context.container),
                      !Task.isCancelled
                else { return }
                captures = (try? HistoryPages.plays(ids, reusing: captures, in: context)) ?? []
                loads += 1
            }
    }
}

/// The list itself, given a page of plays.
private struct HistoryList: View {
    let captures: [Capture]
    /// Whether the first page has been read, before which an empty list isn't news.
    let isLoaded: Bool
    /// Bumped by each read that may have changed rows in place.
    let revision: Int
    let options: HistoryListOptions
    @Binding var selection: Set<PersistentIdentifier>
    @Binding var pendingDelete: Capture?
    let loadMore: () -> Void

    /// The list's sections, grouped once per change rather than on every render.
    @State private var groupedDays = Memo<HistoryDaysKey, [HistoryDay]>()
    /// How many plays the oldest day on the page has in all, counted off the main actor.
    @State private var oldestDay: (day: Date, count: Int)?
    /// Bumped by each save and each batch of synced changes, which can move a play between
    /// filters without changing how many plays there are.
    @State private var storeChanges = 0
    @Environment(\.modelContext) private var context
    private var playback = CapturePlayback()

    init(
        captures: [Capture],
        isLoaded: Bool,
        revision: Int,
        options: HistoryListOptions,
        selection: Binding<Set<PersistentIdentifier>>,
        pendingDelete: Binding<Capture?>,
        loadMore: @escaping () -> Void
    ) {
        self.captures = captures
        self.isLoaded = isLoaded
        self.revision = revision
        self.options = options
        _selection = selection
        _pendingDelete = pendingDelete
        self.loadMore = loadMore
    }

    private var filter: HistoryFilter { options.filter }
    private var source: SourceScope { options.source }
    private var sort: HistorySort { options.sort }

    var body: some View {
        List(selection: $selection) {
            ForEach(days, id: \.day) { day in
                Section {
                    ForEach(day.captures) { capture in
                        row(capture)
                    }
                } header: {
                    if sort.isByDay {
                        DayHeader(day: day.day, count: day.count)
                    }
                }
            }
            // The next page is read as this comes into view: a row of its own, so it works
            // while selecting and when the last play read is one waiting on Undo. A new page
            // makes it new, so it asks again if it's still on screen.
            if hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                    .id(options.limit)
                    .onAppear(perform: loadMore)
            }
        }
        .listStyle(.plain)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .overlay {
            if isLoaded, days.isEmpty, !hasMore {
                if filter == .all, source != .all {
                    ContentUnavailableView("Nothing from \(Text(source.title))", systemImage: source.symbol)
                } else if filter == .all {
                    ContentUnavailableView(
                        "No History Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Songs you play in Apple Music will collect here.")
                    )
                } else {
                    ContentUnavailableView("No \(Text(filter.title))", systemImage: filter.symbol)
                }
            }
        }
        .onStoreChange(of: context) { storeChanges += 1 }
        // Day headers move at midnight even when no play does.
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                storeChanges += 1
            }
        }
        // The oldest day on the page may carry on past it, so its count comes from the store
        // rather than from the rows that happen to be loaded.
        .task(id: oldestDayKey) {
            guard let key = oldestDayKey,
                  let interval = Calendar.current.dateInterval(of: .day, for: key.day)
            else {
                oldestDay = nil
                return
            }
            let count = await Self.count(filter.descriptor(in: interval, source: source), in: context.container)
            guard !Task.isCancelled else { return }
            oldestDay = count.map { (key.day, $0) }
        }
    }

    private func row(_ capture: Capture) -> some View {
        NavigationLink(value: Route.song(SongIdentity.key(title: capture.title, artistName: capture.artistName))) {
            CaptureRow(capture: capture, showsScrobbleState: options.isScrobbling, showsDate: !sort.isByDay)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .swipeActions(edge: .leading) {
            if playback.canPlay([capture]), playback.canQueue {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    playback.enqueue([capture], next: true)
                }
                .tint(.indigo)
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    playback.enqueue([capture], next: false)
                }
                .tint(.orange)
            }
        }
        .swipeActions(edge: .trailing) {
            if options.canDelete {
                // Not `role: .destructive`: that removes the row the moment it's tapped, before
                // the confirmation, and the list then no longer matches what it was given.
                Button("Delete", systemImage: "trash") {
                    pendingDelete = capture
                }
                .tint(.red)
            }
        }
        .contextMenu { PlayActions(capture: capture, onDelete: { pendingDelete = capture }) }
    }

    /// Whether the page is full, so there may be older plays still to read.
    private var hasMore: Bool {
        HistoryPages.hasMore(read: captures.count, limit: options.limit)
    }

    /// The plays not waiting on Undo, by day, or as one run in any other order. Worked out in
    /// the same pass as the read it comes from, so a deleted play is never drawn from a
    /// stale copy.
    private var days: [HistoryDay] {
        groupedDays.value(for: daysKey) {
            HistoryDay.sections(of: captures, hiding: options.pending, byDay: sort.isByDay, hasMore: hasMore, oldestDay: oldestDay)
        }
    }

    /// The oldest day loaded, when the page may have cut it short.
    private var oldestDayKey: OldestDayKey? {
        guard sort.isByDay, hasMore, let last = captures.last else { return nil }
        return OldestDayKey(day: Calendar.current.startOfDay(for: last.capturedAt), storeChanges: storeChanges, filter: filter, source: source)
    }

    /// What the sections depend on, cheap to compare: the page's size and ends rather than
    /// every row, plus the store's saves for changes in place.
    private var daysKey: HistoryDaysKey {
        HistoryDaysKey(
            count: captures.count,
            newest: captures.first?.persistentModelID,
            oldest: captures.last?.persistentModelID,
            storeChanges: storeChanges,
            revision: revision,
            filter: filter,
            source: source,
            sort: sort,
            deletions: options.deletions,
            oldestDayCount: oldestDay?.count
        )
    }

    /// A count from a context of its own, off the main actor.
    @concurrent
    private static func count(_ descriptor: FetchDescriptor<Capture>, in container: ModelContainer) async -> Int? {
        try? ModelContext(container).fetchCount(descriptor)
    }
}

private struct OldestDayKey: Equatable {
    var day: Date
    var storeChanges: Int
    var filter: HistoryFilter
    var source: SourceScope
}

struct HistoryDaysKey: Equatable {
    var count: Int
    var newest: PersistentIdentifier?
    var oldest: PersistentIdentifier?
    var storeChanges: Int
    var revision: Int
    var filter: HistoryFilter
    var source: SourceScope
    var sort: HistorySort
    var deletions: Int
    var oldestDayCount: Int?
}

/// A day's name and how many songs it had, at the size Music sets a list's section headers.
struct DayHeader: View {
    let day: Date
    let count: Int

    var body: some View {
        AdaptiveStack(verticalAlignment: .firstTextBaseline) {
            Text(Format.day(day))
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text("^[\(count) song](inflect: true)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

#Preview("Day header") {
    List {
        Section {
            Text(verbatim: "Slow Burn")
        } header: {
            DayHeader(day: .now, count: 23)
        }
    }
    .listStyle(.plain)
}
