/// Plays deleted from a history list but not yet from the store, so the last delete can be
/// undone.
///
/// The rows leave the list at once. The store only loses them when the delete is committed:
/// when the Undo offer ends, another delete replaces it, or the list goes away. Undo then only
/// shows them again, and nothing deleted ever has to be put back into the store or synced twice.
public nonisolated struct HistoryDeletion<ID: Hashable & Sendable>: Sendable {
    /// The last delete, still undoable.
    public private(set) var pending: Set<ID> = []
    /// Bumped by each delete, so an Undo offer can tell it's still the one it was made for.
    public private(set) var generation = 0

    public init() {}

    public func hides(_ id: ID) -> Bool {
        pending.contains(id)
    }

    /// Deletes `ids` from the list. Returns the earlier delete, which can no longer be undone
    /// and is for the store to commit now.
    public mutating func delete(_ ids: some Sequence<ID>) -> Set<ID> {
        let ids = Set(ids).subtracting(pending)
        guard !ids.isEmpty else { return [] }
        let earlier = pending
        pending = ids
        generation += 1
        return earlier
    }

    /// Shows the last delete's plays again. Returns whether there was one.
    @discardableResult
    public mutating func undo() -> Bool {
        guard !pending.isEmpty else { return false }
        pending = []
        generation += 1
        return true
    }

    /// The plays to delete from the store now, after which nothing is undoable. Bumps
    /// ``generation`` too, so a list redraws whether the store's delete works or not.
    public mutating func commit() -> Set<ID> {
        guard !pending.isEmpty else { return [] }
        defer {
            pending = []
            generation += 1
        }
        return pending
    }
}
