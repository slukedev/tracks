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
    @State private var editMode = EditMode.inactive
    @State private var selection = Set<PersistentIdentifier>()
    @State private var deletion = HistoryDeletion<PersistentIdentifier>()
    @State private var deletedCount = 0
    /// Written last when Settings connects or disconnects Last.fm, so the rows follow it.
    @AppStorage(LastFMSessionStore.usernameDefaultsKey, store: CaptureSettings.sharedDefaults)
    private var lastFMUsername: String?
    private var sources = SourceScopeSetting()

    var body: some View {
        HistoryList(
            filter: filter,
            sort: sort,
            source: sources.scope,
            limit: limit,
            isScrobbling: isScrobbling,
            isSelecting: editMode.isEditing,
            deletion: deletion,
            selection: $selection,
            pendingDelete: $pendingDelete,
            loadMore: { limit += HistoryPage.size }
        )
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
            if !deletion.pending.isEmpty, !editMode.isEditing {
                UndoDeleteBar(count: deletedCount) {
                    withAnimation(motion) { _ = deletion.undo() }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(motion, value: deletion.generation)
        .deleteConfirmation(for: $pendingDelete, delete: { delete([$0]) })
        // A different filter or order starts again from the top.
        .onChange(of: filter) { limit = HistoryPage.size }
        .onChange(of: sort) { limit = HistoryPage.size }
        .onChange(of: sources.scope) { limit = HistoryPage.size }
        .onChange(of: lastFMUsername, initial: true) {
            isScrobbling = LastFMSessionStore.current != nil
        }
        // The Undo offer lasts a few seconds, then the store loses the plays.
        .task(id: deletion.generation) {
            guard !deletion.pending.isEmpty else { return }
            // Long enough to read and reach, longer when VoiceOver has to get there.
            try? await Task.sleep(for: .seconds(voiceOverEnabled ? 20 : 8))
            guard !Task.isCancelled else { return }
            withAnimation(motion) { commitDeletion() }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { commitDeletion() } }
        .onDisappear(perform: commitDeletion)
    }

    private var motion: Animation? {
        Design.Motion.reduced(.snappy, reduceMotion: reduceMotion)
    }

    private var isFiltered: Bool {
        filter != .all || sources.scope != .all
    }

    private var optionsMenu: some View {
        Menu("Sort and Filter", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
            Section("Sort By") {
                ForEach(HistorySort.Field.allCases, id: \.self) { field in
                    Button {
                        sort = sort.choosing(field)
                    } label: {
                        if field == sort.field {
                            Label(field.title, systemImage: sort.order == field.firstOrder ? "chevron.down" : "chevron.up")
                        } else {
                            Text(field.title)
                        }
                    }
                    .accessibilityAddTraits(field == sort.field ? .isSelected : [])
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
            SelectionPlayMenu(ids: selection)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button("Delete", systemImage: "trash", role: .destructive) {
                delete(selection)
                endSelecting()
            }
            .disabled(selection.isEmpty)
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
        guard !ids.isEmpty else { return }
        let committed = withAnimation(motion) { deletion.delete(ids) }
        deletedCount = deletion.pending.count
        try? model.store?.deletePlays(committed)
        AccessibilityNotification.Announcement(AttributedString(localized: "^[\(deletedCount) play](inflect: true) deleted")).post()
    }

    private func commitDeletion() {
        try? model.store?.deletePlays(deletion.commit())
    }
}

/// Play, Play Next and Play Last for the selected plays, in the list's order.
private struct SelectionPlayMenu: View {
    let ids: Set<PersistentIdentifier>
    @Environment(\.modelContext) private var context
    private var playback = CapturePlayback()

    init(ids: Set<PersistentIdentifier>) {
        self.ids = ids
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

    /// Read from the store when acted on, newest first.
    private var captures: [Capture] {
        let chosen = Array(ids)
        let found = (try? context.fetch(FetchDescriptor<Capture>(
            predicate: #Predicate { chosen.contains($0.persistentModelID) },
            sortBy: [SortDescriptor(\.capturedAt, order: .reverse)]
        ))) ?? []
        return playback.canPlay(found) ? found : []
    }
}

/// "3 Plays Deleted" and Undo, floating over the foot of the list while the delete can still
/// be taken back.
private struct UndoDeleteBar: View {
    let count: Int
    let undo: () -> Void

    var body: some View {
        HStack(spacing: Design.Spacing.medium) {
            Text("^[\(count) Play](inflect: true) Deleted")
                .font(.subheadline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", action: undo)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, Design.Spacing.large)
        .frame(minHeight: Design.Control.minimumTarget + Design.Spacing.small)
        .glassEffect(.regular, in: .capsule)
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
}

/// The list itself, whose query is rebuilt when the filter, order or page count changes.
private struct HistoryList: View {
    let filter: HistoryFilter
    let sort: HistorySort
    let source: SourceScope
    let limit: Int
    let isScrobbling: Bool
    let isSelecting: Bool
    let deletion: HistoryDeletion<PersistentIdentifier>
    @Binding var selection: Set<PersistentIdentifier>
    @Binding var pendingDelete: Capture?
    let loadMore: () -> Void

    /// Animated, so a song that just finished slides in at the top.
    @Query private var captures: [Capture]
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
        filter: HistoryFilter,
        sort: HistorySort,
        source: SourceScope,
        limit: Int,
        isScrobbling: Bool,
        isSelecting: Bool,
        deletion: HistoryDeletion<PersistentIdentifier>,
        selection: Binding<Set<PersistentIdentifier>>,
        pendingDelete: Binding<Capture?>,
        loadMore: @escaping () -> Void
    ) {
        self.filter = filter
        self.sort = sort
        self.source = source
        self.limit = limit
        self.isScrobbling = isScrobbling
        self.isSelecting = isSelecting
        self.deletion = deletion
        _selection = selection
        _pendingDelete = pendingDelete
        self.loadMore = loadMore
        _captures = Query(filter.descriptor(sortBy: sort.descriptors, source: source, limit: limit), animation: .default)
    }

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
        }
        .listStyle(.plain)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .overlay {
            if days.isEmpty {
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
            CaptureRow(capture: capture, showsScrobbleState: isScrobbling, showsDate: !sort.isByDay)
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
            // Not `role: .destructive`: that removes the row the moment it's tapped, before
            // the confirmation, and the list then no longer matches what it was given.
            Button("Delete", systemImage: "trash") {
                pendingDelete = capture
            }
            .tint(.red)
        }
        .contextMenu { PlayActions(capture: capture, canDelete: true, onDelete: { pendingDelete = capture }) }
        .onAppear {
            if hasMore, !isSelecting, capture.persistentModelID == captures.last?.persistentModelID {
                loadMore()
            }
        }
    }

    /// Whether the page is full, so there may be older plays still to read.
    private var hasMore: Bool {
        captures.count >= limit
    }

    /// The plays not waiting on Undo, by day, or as one run in any other order. Worked out in
    /// the same pass as the query it comes from, so a deleted play is never drawn from a
    /// stale copy.
    private var days: [HistoryDay] {
        groupedDays.value(for: daysKey) {
            let shown = deletion.pending.isEmpty ? captures : captures.filter { !deletion.hides($0.persistentModelID) }
            guard sort.isByDay else {
                return shown.isEmpty ? [] : [HistoryDay(day: .distantPast, captures: shown, count: shown.count)]
            }
            var days = HistoryDay.group(shown)
            if hasMore, let oldestDay, days.last?.day == oldestDay.day {
                // Plays waiting on Undo are still in the store's count.
                let waiting = deletion.pending.isEmpty ? 0 : captures.count {
                    deletion.hides($0.persistentModelID) && Calendar.current.isDate($0.capturedAt, inSameDayAs: oldestDay.day)
                }
                days[days.count - 1].count = oldestDay.count - waiting
            }
            return days
        }
    }

    /// The oldest day loaded, when the page may have cut it short.
    private var oldestDayKey: OldestDayKey? {
        guard sort.isByDay, hasMore, let last = captures.last else { return nil }
        return OldestDayKey(day: Calendar.current.startOfDay(for: last.capturedAt), storeChanges: storeChanges, filter: filter, source: source)
    }

    /// What the sections depend on, cheap to compare: the query's size and ends rather
    /// than every row, plus the store's saves for changes in place.
    private var daysKey: HistoryDaysKey {
        HistoryDaysKey(
            count: captures.count,
            newest: captures.first?.persistentModelID,
            oldest: captures.last?.persistentModelID,
            storeChanges: storeChanges,
            filter: filter,
            source: source,
            sort: sort,
            deletions: deletion.generation,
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
    var filter: HistoryFilter
    var source: SourceScope
    var sort: HistorySort
    var deletions: Int
    var oldestDayCount: Int?
}

/// One day's plays, newest first.
struct HistoryDay {
    let day: Date
    var captures: [Capture]
    /// How many plays the day has in all, which for the last day on a page can be more than
    /// are loaded.
    var count: Int

    /// Groups plays that are already newest first by the day they were played.
    static func group(_ captures: [Capture], calendar: Calendar = .current) -> [HistoryDay] {
        var groups: [HistoryDay] = []
        var days = CalendarUnitCursor(calendar: calendar, unit: .day)
        for capture in captures {
            let day = days.start(of: capture.capturedAt) ?? calendar.startOfDay(for: capture.capturedAt)
            if groups.last?.day == day {
                groups[groups.count - 1].captures.append(capture)
                groups[groups.count - 1].count += 1
            } else {
                groups.append(HistoryDay(day: day, captures: [capture], count: 1))
            }
        }
        return groups
    }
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
