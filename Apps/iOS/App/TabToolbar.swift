import SwiftUI
import TracksCore

extension View {
    /// The top of a tab's first page, the same on every tab: a large title that folds into the
    /// bar as the page scrolls, as Music's do, then the page's own actions, then Settings at the
    /// trailing end. Play adds Your Devices beside Settings.
    ///
    /// - Parameters:
    ///   - hasSearchDrawer: for Search, whose field sits under the bar.
    ///   - showsDevices: Your Devices beside Settings, for Play's pages.
    ///   - opensDevicesAtLaunch: for the one page that answers `-TracksDevices YES`.
    ///   - opensSettingsAtLaunch: for the one page that answers `-TracksSettings`.
    ///   - actions: the page's own items, at `.primaryAction`. Give rare ones
    ///     `.visibilityPriority(.low)` so a crowded bar folds them into its overflow first.
    func tabRoot<Actions: ToolbarContent>(
        _ title: LocalizedStringKey,
        hasSearchDrawer: Bool = false,
        showsDevices: Bool = false,
        opensDevicesAtLaunch: Bool = false,
        opensSettingsAtLaunch: Bool = false,
        showsSettings: Bool = true,
        @ToolbarContentBuilder actions: () -> Actions
    ) -> some View {
        modifier(TabRoot(
            showsSettingsButton: showsSettings,
            title: title,
            hasSearchDrawer: hasSearchDrawer,
            showsDevicesButton: showsDevices,
            opensDevicesAtLaunch: opensDevicesAtLaunch,
            opensSettingsAtLaunch: opensSettingsAtLaunch,
            hasActions: true,
            actions: actions()
        ))
    }

    func tabRoot(
        _ title: LocalizedStringKey,
        hasSearchDrawer: Bool = false,
        showsDevices: Bool = false,
        opensDevicesAtLaunch: Bool = false,
        opensSettingsAtLaunch: Bool = false
    ) -> some View {
        // No actions of its own: nothing before Settings, not even a spacer. An empty group
        // there made the bar fold its buttons into its overflow while the large title showed.
        modifier(TabRoot(
            title: title,
            hasSearchDrawer: hasSearchDrawer,
            showsDevicesButton: showsDevices,
            opensDevicesAtLaunch: opensDevicesAtLaunch,
            opensSettingsAtLaunch: opensSettingsAtLaunch,
            hasActions: false,
            actions: ToolbarSpacer(.fixed, placement: .primaryAction)
        ))
    }
}

private struct TabRoot<Actions: ToolbarContent>: ViewModifier {
    let showsSettingsButton: Bool
    let title: LocalizedStringKey
    let hasSearchDrawer: Bool
    let showsDevicesButton: Bool
    let opensDevicesAtLaunch: Bool
    let hasActions: Bool
    let actions: Actions
    @State private var showsSettings: Bool
    @AppStorage(NearbyDevices.storageKey) private var showsDevices = true

    init(showsSettingsButton: Bool = true, title: LocalizedStringKey, hasSearchDrawer: Bool, showsDevicesButton: Bool, opensDevicesAtLaunch: Bool, opensSettingsAtLaunch: Bool, hasActions: Bool, actions: Actions) {
        self.showsSettingsButton = showsSettingsButton
        self.title = title
        self.hasSearchDrawer = hasSearchDrawer
        self.showsDevicesButton = showsDevicesButton
        self.opensDevicesAtLaunch = opensDevicesAtLaunch
        self.hasActions = hasActions
        self.actions = actions
        _showsSettings = State(initialValue: opensSettingsAtLaunch)
    }

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            // A drawer search field shrinks a `.large` title into the bar; Search keeps it large
            // on the bar's row instead, the same size as the other tabs' titles.
            .toolbarTitleDisplayMode(hasSearchDrawer ? .inlineLarge : .large)
            // Soft, as Music's tab roots are: the automatic style draws a hard band under the
            // bar once the page scrolls.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar {
                if hasActions {
                    actions
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                // Next to Settings with no spacer, so they share one capsule. The page's own
                // actions fold into the overflow before these do.
                if showsDevicesButton {
                    ToolbarItem(placement: .primaryAction) {
                        DevicesButton(opensAtLaunch: opensDevicesAtLaunch)
                    }
                    .hidden(!showsDevices)
                    .visibilityPriority(.high)
                }
                if showsSettingsButton {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Settings", systemImage: "gearshape") { showsSettings = true }
                    }
                    .visibilityPriority(.high)
                }
            }
            .sheet(isPresented: $showsSettings) {
                SettingsSheet()
            }
    }
}
