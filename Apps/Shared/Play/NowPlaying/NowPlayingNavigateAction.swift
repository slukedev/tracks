import SwiftUI

/// Where Now Playing's menus lead, set by the player that shows them.
struct NowPlayingNavigateAction: Equatable {
    let run: @MainActor (NowPlayingDestination) -> Void

    /// A player leads to the same places however often it redraws, so a new one made as it
    /// does doesn't redraw everything that reads it.
    static func == (lhs: Self, rhs: Self) -> Bool { true }

    @MainActor
    func callAsFunction(_ destination: NowPlayingDestination) {
        run(destination)
    }
}

extension EnvironmentValues {
    @Entry var nowPlayingNavigate: NowPlayingNavigateAction?
}
