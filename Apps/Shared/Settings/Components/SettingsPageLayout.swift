import SwiftUI

#if os(iOS)
extension View {
    /// A page that opens on a `SettingsHero`: the bar takes the title only once the hero has
    /// scrolled away, so the name is never on screen twice.
    func settingsPage(_ title: LocalizedStringKey) -> some View {
        modifier(SettingsPageTitle(title: title))
    }
}

private struct SettingsPageTitle: ViewModifier {
    var title: LocalizedStringKey
    @State private var isHeroHidden = false

    func body(content: Content) -> some View {
        content
            .navigationTitle(isHeroHidden ? title : "")
            .navigationBarTitleDisplayMode(.inline)
            // The hero opens the page just under the bar, as Settings' own pages do, rather
            // than under a group's worth of empty margin.
            .contentMargins(.top, Design.Spacing.small, for: .scrollContent)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                // Roughly the hero's height at the default text size. A threshold on the
                // scroll offset, never a measured size fed back into layout.
                geometry.contentOffset.y + geometry.contentInsets.top > 150
            } action: { _, hidden in
                isHeroHidden = hidden
            }
    }
}
#endif

#if os(macOS)
import AppKit

extension View {
    /// A grouped form at the Settings window's width, as tall as its content up to what fits
    /// on screen, and scrolling past that.
    func settingsPane() -> some View {
        settingsForm(width: SettingsPaneLayout.width)
    }

    /// The same form in a sheet or popover, which keeps the narrower width it always had: the
    /// Settings window is only wider to fit its toolbar's tabs.
    func settingsSheet() -> some View {
        settingsForm(width: SettingsPaneLayout.sheetWidth)
    }

    private func settingsForm(width: CGFloat) -> some View {
        SettingsPaneLayout(width: width) {
            self
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
        }
    }
}

/// The height comes from the form's ideal size, never from anything measured and stored, so
/// AppKit has nothing to loop on as the window resizes to each pane.
struct SettingsPaneLayout: Layout {
    /// Room for every pane's tab in the window's toolbar, Menu Bar included, with none folded
    /// into an overflow menu.
    static let width: CGFloat = 560
    /// Sheets' and popovers' forms.
    static let sheetWidth: CGFloat = 520

    var width: CGFloat = Self.width

    private var tallest: CGFloat {
        max(420, (NSScreen.main?.visibleFrame.height ?? 900) - 160)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let form = subviews.first else { return .zero }
        let natural = form.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return CGSize(width: width, height: min(natural, tallest))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
#endif
