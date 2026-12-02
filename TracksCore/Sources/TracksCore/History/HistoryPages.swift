import Foundation
import SwiftData

/// Reading a history list a page at a time.
public enum HistoryPages {
    /// Whether the page read was full, so older plays may still be in the store. Counted on
    /// what was read, plays waiting on Undo included, never on the rows left showing.
    public static func hasMore(read: Int, limit: Int) -> Bool {
        read >= limit
    }

    /// The page's plays in order, as ids, read on a context of its own off the main actor.
    ///
    /// For orders the store has no index for (title, artist, album, source): sorting a long
    /// history by a name is the slowest read a list makes.
    @concurrent
    public static func identifiers(
        _ descriptor: FetchDescriptor<Capture>,
        in container: ModelContainer
    ) async throws -> [PersistentIdentifier] {
        // A context of its own has no unsaved changes, and identifiers can't be sorted
        // with them.
        var descriptor = descriptor
        descriptor.includePendingChanges = false
        return try ModelContext(container).fetchIdentifiers(descriptor)
    }

    /// The plays for `ids`, in their order, skipping any deleted since the ids were read.
    ///
    /// Plays in `loaded` are used as they are, so the next page or a save only reads the
    /// plays it adds: the main context keeps the ones it has up to date. The rest are looked
    /// up by identity, which the store finds without sorting anything.
    public static func plays(
        _ ids: [PersistentIdentifier],
        reusing loaded: [Capture] = [],
        in context: ModelContext
    ) throws -> [Capture] {
        guard !ids.isEmpty else { return [] }
        var byID = Dictionary(loaded.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = ids.filter { byID[$0] == nil }
        if !missing.isEmpty {
            let rows = try context.fetch(FetchDescriptor<Capture>(predicate: #Predicate { missing.contains($0.persistentModelID) }))
            for row in rows { byID[row.persistentModelID] = row }
        }
        return ids.compactMap { byID[$0] }
    }
}

/// One section of a history list: a day's plays newest first, or every play in another order.
public struct HistoryDay {
    public let day: Date
    public var captures: [Capture]
    /// How many plays the day has in all, which for the last day on a page can be more than
    /// are loaded.
    public var count: Int

    public init(day: Date, captures: [Capture], count: Int) {
        self.day = day
        self.captures = captures
        self.count = count
    }

    /// Groups plays that are already newest first by the day they were played.
    public static func group(_ captures: [Capture], calendar: Calendar = .current) -> [HistoryDay] {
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

    /// A list's sections: the plays not waiting on Undo, by day, or as one run in any other
    /// order.
    ///
    /// - Parameters:
    ///   - hasMore: whether the page was full, so its oldest day may carry on past it.
    ///   - oldestDay: that day's count from the store. It replaces the count of the rows
    ///     loaded, less the plays on that day still waiting on Undo, which the store hasn't
    ///     lost yet.
    public static func sections(
        of captures: [Capture],
        hiding pending: Set<PersistentIdentifier>,
        byDay: Bool,
        hasMore: Bool,
        oldestDay: (day: Date, count: Int)?,
        calendar: Calendar = .current
    ) -> [HistoryDay] {
        let shown = pending.isEmpty ? captures : captures.filter { !pending.contains($0.persistentModelID) }
        guard byDay else {
            return shown.isEmpty ? [] : [HistoryDay(day: .distantPast, captures: shown, count: shown.count)]
        }
        var days = group(shown, calendar: calendar)
        if hasMore, let oldestDay, days.last?.day == oldestDay.day {
            let waiting = pending.isEmpty ? 0 : captures.count {
                pending.contains($0.persistentModelID) && calendar.isDate($0.capturedAt, inSameDayAs: oldestDay.day)
            }
            days[days.count - 1].count = oldestDay.count - waiting
        }
        return days
    }
}
