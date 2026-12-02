import Foundation
import SwiftData

/// The order a history list is in: one field, either way. The Mac's table sorts by a column;
/// the iPhone's list offers the same fields from its menu.
public nonisolated struct HistorySort: Hashable, Sendable {
    public enum Field: String, CaseIterable, Sendable {
        case played, title, artist, album, source

        /// The order a first choice of the field gives: names A to Z, the newest plays first.
        public var firstOrder: SortOrder {
            self == .played ? .reverse : .forward
        }
    }

    public var field: Field
    public var order: SortOrder

    /// Newest plays first, the order History opens in.
    public static let played = HistorySort(field: .played, order: .reverse)

    public init(field: Field, order: SortOrder) {
        self.field = field
        self.order = order
    }

    /// Plays grouped under the day they were played, which only reads right in date order.
    public var isByDay: Bool { field == .played }

    /// Choosing a field: the one already chosen turns around, as in Files; another starts in
    /// its first order.
    public func choosing(_ field: Field) -> HistorySort {
        if field == self.field {
            HistorySort(field: field, order: order == .forward ? .reverse : .forward)
        } else {
            HistorySort(field: field, order: field.firstOrder)
        }
    }

    /// The same order, for the store to sort by. Plays that tie on a name stay newest first,
    /// so a page never reshuffles between loads.
    public var descriptors: [SortDescriptor<Capture>] {
        let newest = SortDescriptor(\Capture.capturedAt, order: .reverse)
        return switch field {
        case .played: [SortDescriptor(\Capture.capturedAt, order: order)]
        case .title: [SortDescriptor(\Capture.title, comparator: .localizedStandard, order: order), newest]
        case .artist: [SortDescriptor(\Capture.artistName, comparator: .localizedStandard, order: order), newest]
        case .album: [SortDescriptor(\Capture.albumTitle, comparator: .localizedStandard, order: order), newest]
        case .source: [SortDescriptor(\Capture.kindRawValue, order: order), newest]
        }
    }
}

extension HistorySort: RawRepresentable {
    /// "title.forward", for `@AppStorage`.
    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ".")
        guard parts.count == 2, let field = Field(rawValue: String(parts[0])) else { return nil }
        switch parts[1] {
        case "forward": self.init(field: field, order: .forward)
        case "reverse": self.init(field: field, order: .reverse)
        default: return nil
        }
    }

    public var rawValue: String {
        "\(field.rawValue).\(order == .forward ? "forward" : "reverse")"
    }
}
