import Foundation
import Observation
import SwiftData

/// A history list's undoable delete, from the tap to the store's save.
///
/// The plays leave the list at once. The store keeps them until the Undo offer ends: after
/// its time is up, when the app goes to the background, when the list goes away, or when
/// another delete takes its place. Until then Last.fm isn't sent them, so a play deleted
/// before it was scrobbled never is, unless the delete is undone.
@MainActor
@Observable
public final class HistoryDeleteSession {
    /// Where the plays waiting on Undo are, for the list to hide.
    public private(set) var deletion = HistoryDeletion<PersistentIdentifier>()
    /// How many plays the Undo offer brings back: only those still in the store when they
    /// were deleted, since a sync can remove some while they're selected.
    public private(set) var count = 0
    /// Whether any of them had reached Last.fm, where deleting them here leaves them.
    public private(set) var includesScrobbled = false
    /// How many plays the store last failed to delete, which are back in the list. Cleared
    /// by whoever tells the person.
    public var failedCount: Int?

    /// Where the app is, as far as the Undo offer goes: only leaving for the background ends
    /// it. Control Center, a call's banner or the app switcher only make the app inactive.
    public enum AppState: Sendable {
        case active, inactive, background
    }

    @ObservationIgnored private let store: TracksStore
    @ObservationIgnored private let remove: @MainActor (Set<PersistentIdentifier>) throws -> Void
    @ObservationIgnored private let released: @MainActor () -> Void
    @ObservationIgnored private var expiry: Task<Void, Never>?

    /// - Parameters:
    ///   - released: called once held plays are no longer held, deleted or back, so
    ///     whatever was waiting behind them can go to Last.fm.
    ///   - remove: deletes from the store; replaceable so a test can make it fail.
    public init(
        store: TracksStore,
        released: @escaping @MainActor () -> Void = {},
        remove: (@MainActor (Set<PersistentIdentifier>) throws -> Void)? = nil
    ) {
        self.store = store
        self.released = released
        self.remove = remove ?? { [unowned store] in try store.deletePlays($0) }
    }

    /// Whether there's a delete to undo.
    public var canUndo: Bool { !deletion.pending.isEmpty }

    /// Takes `ids` out of the list now and offers Undo for `window`. Commits the delete
    /// before it, which can't be undone any more.
    public func delete(_ ids: Set<PersistentIdentifier>, undoFor window: Duration) {
        let chosen = Array(ids)
        let rows = (try? store.context.fetch(FetchDescriptor<Capture>(
            predicate: #Predicate { chosen.contains($0.persistentModelID) }
        ))) ?? []
        let fresh = rows.filter { !deletion.hides($0.persistentModelID) }
        guard !fresh.isEmpty else { return }
        let earlier = deletion.delete(fresh.map(\.persistentModelID))
        count = fresh.count
        includesScrobbled = fresh.contains { $0.scrobbledAt != nil }
        store.playsAwaitingDeletion = deletion.pending
        persist(earlier)

        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.commit()
        }
    }

    /// Shows the plays again, and lets Last.fm have them.
    public func undo() {
        expiry?.cancel()
        guard deletion.undo() else { return }
        store.playsAwaitingDeletion = []
        released()
    }

    /// Deletes the plays from the store now. Nothing is undoable after this.
    public func commit() {
        expiry?.cancel()
        let ids = deletion.commit()
        guard !ids.isEmpty else { return }
        store.playsAwaitingDeletion = []
        persist(ids)
        released()
    }

    /// Ends the Undo offer when the app leaves for the background, where it may be quit.
    public func appChanged(to state: AppState) {
        if state == .background { commit() }
    }

    /// A store that can't delete them leaves the plays where they were, back in the list
    /// since they're no longer waiting on Undo.
    private func persist(_ ids: Set<PersistentIdentifier>) {
        guard !ids.isEmpty else { return }
        do {
            try remove(ids)
        } catch {
            failedCount = ids.count
        }
    }
}
