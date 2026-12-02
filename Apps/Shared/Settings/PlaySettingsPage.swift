import SwiftUI
import TracksCore

/// Settings ▸ Play, and the Mac's Play pane: downloads and streaming, Tracks Radio, where
/// Tracks opens, explicit songs, how one song leads into the next, the Play tab's layout, and
/// the memory behind its mixes.
///
/// Only what applies on each: the Mac has no Offline Mode, Shake to Play, Driving or cellular
/// streaming, and no song transitions, since none of its players crossfades. A pane has
/// nowhere to push, so the Mac opens sheets where the iPhone pushes a page.
struct PlaySettingsPage: View {
    @AppStorage(OpeningTab.storageKey) private var openingTab: OpeningTab = .standard
    @AppStorage(PlayPreferences.allowsExplicitKey) private var allowsExplicit = true
    @AppStorage(PlayPreferences.tracksRadioKey) private var isRadioOn = true
    @AppStorage(PlayPreferences.radioTuningKey) private var storedTuning = ""
    @AppStorage(PlayPreferences.layoutKey) private var storedLayout = ""
    @AppStorage(PlayPreferences.songDestinationKey) private var songDestination = SongDestination.tracks
    /// The Mac's one streaming setting, for every network; Wi-Fi's on iPhone.
    @AppStorage(StreamQuality.wiFiKey) private var wiFiQuality = StreamQuality.original
    @AppStorage(StreamQuality.downloadKey) private var downloadQuality = StreamQuality.original
    @AppStorage(AutomaticDownloads.storageKey) private var automaticDownloads = true
    @AppStorage(PlayPreferences.radioDownloadsFirstKey) private var radioDownloadsFirst = true
    @AppStorage(PlayPreferences.radioDeletesAfterPlayingKey) private var radioDeletesAfterPlaying = false
    @AppStorage(SuggestionMode.storageKey) private var suggestionMode = SuggestionMode.everything
    @Environment(AppModel.self) private var model
    @Environment(YourMusic.self) private var music
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @AppStorage(PlayPreferences.transitionKey) private var transition: SongTransition = .off
    @AppStorage(PlayPreferences.crossfadeSecondsKey) private var crossfadeSeconds = PlayPreferences.defaultCrossfadeSeconds
    @AppStorage(StreamQuality.cellularKey) private var cellularQuality = StreamQuality.original
    @AppStorage(PlayPreferences.shakeToPlayKey) private var shakeToPlay = true
    @AppStorage(OfflineMode.storageKey) private var isOfflineModeOn = false
    @Environment(DownloadedSongs.self) private var downloads
    #else
    @AppStorage(PlayPreferences.radioFollowsTimeKey) private var radioFollowsTime = true
    @AppStorage(PlayPreferences.radioDayKey) private var storedRadioDay = ""
    @Environment(\.openWindow) private var openWindow
    @State private var showsTuner = false
    @State private var showsRadioDay = ThroughTheDaySheet.opensAtLaunch
    @State private var editsLayout = false
    #endif

    private var layout: PlayLayout { PlayLayout(stored: storedLayout) }
    /// Files or a server are among the sources: their downloads come into Tracks Radio.
    private var hasOwnMusic: Bool { model.playerSources.contains(.yourMusic) }

    var body: some View {
        #if os(iOS)
        ScrollViewReader { proxy in
            form
            #if DEBUG
            // -TracksSettingsScroll radio (or mixes) opens the page scrolled there, for screenshots.
            .task {
                guard let target = UserDefaults.standard.string(forKey: "TracksSettingsScroll").flatMap(DebugScroll.init) else { return }
                try? await Task.sleep(for: .seconds(1))
                proxy.scrollTo(target, anchor: .top)
            }
            #endif
        }
        // Menus truncate their value beside a long label at the largest sizes; a pushed list
        // shows every option in full.
        .modifier(AccessiblePickers())
        .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: model.playerSources)
        .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: transition)
        .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: isRadioOn)
        .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: radioDownloadsFirst)
        .settingsPage("Play")
        #else
        form
            .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: model.playerSources)
            .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: isRadioOn)
            .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: radioDownloadsFirst)
            .animation(SettingsMotion.row(reduceMotion: reduceMotion), value: radioFollowsTime)
            #if DEBUG
            // -TracksSettingsAnchor center (or bottom) opens the pane scrolled there, for screenshots.
            .defaultScrollAnchor(PlaySettingsScreenshot.anchor)
            #endif
            .settingsPane()
            #if DEBUG
            .onAppear(perform: PlaySettingsScreenshot.applyAppearance)
            #endif
            .sheet(isPresented: $showsTuner) { RadioTunerSheet() }
            .sheet(isPresented: $showsRadioDay) { ThroughTheDaySheet() }
            .sheet(isPresented: $editsLayout) { PlayLayoutEditor() }
        #endif
    }

    private var form: some View {
        let status = PlaySettingsWords.status(standing)
        return Form {
            SettingsHero("Play", subtitle: status.tone.apply(to: Text(status.line)), systemImage: "play.fill", tint: .indigo)

            DownloadChoiceSection()
            if music.hasMusic {
                yourMusicSections
            }
            #if os(iOS)
            if hasAppleMusic {
                offlineSection
            }
            #endif
            radioSection
                .debugScrollID(DebugScroll.radio)
            #if os(iOS)
            drivingSection
                .debugScrollID(DebugScroll.driving)
            #endif
            aroundSection
            ResumeSettingsSection()
            NowPlayingBackdropSection()
            #if os(iOS)
            shakeSection
            #endif
            contentSection
            BlockedArtistsSection()
            #if os(iOS)
            if hasAppleMusic {
                // Files and servers play gaplessly; crossfades are Apple Music's.
                transitionSection
            }
            #endif
            layoutSection
            PlaySettingsMixes()
                .debugScrollID(DebugScroll.mixes)
        }
    }

    private var standing: PlaySettingsWords.Standing {
        #if os(iOS)
        PlaySettingsWords.Standing(
            model: model,
            music: music,
            offlineSongs: isOfflineModeOn && downloads.hasLoaded ? downloads.songs.count : nil
        )
        #else
        PlaySettingsWords.Standing(model: model, music: music)
        #endif
    }

    // MARK: - Files and Servers

    @ViewBuilder
    private var yourMusicSections: some View {
        Section {
            Picker("Suggest", selection: $suggestionMode) {
                ForEach(SuggestionMode.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Suggestions")
        } footer: {
            if let footer = PlaySettingsWords.suggestionFooter(suggestionMode) {
                Text(footer)
                    .contentTransition(.opacity)
            }
        }

        PlaySettingsPlaylistMerge()

        #if os(iOS)
        LidarrSettingsLink()
        #else
        PlaySettingsLidarrRow()
        #endif

        Section {
            downloadedRow
            SettingsSwitch("Automatic Downloads", isOn: $automaticDownloads)
            #if os(iOS)
            StreamQualityPicker(title: "Streaming on Wi-Fi", selection: $wiFiQuality)
            StreamQualityPicker(title: "Streaming on Cellular", selection: $cellularQuality)
            #else
            StreamQualityPicker(title: "Streaming", selection: $wiFiQuality)
            #endif
            StreamQualityPicker(title: "Download Quality", selection: $downloadQuality)
        } header: {
            Text("Downloads and Streaming")
        } footer: {
            if let footer = PlaySettingsWords.downloadQualityFooter(downloadQuality) {
                Text(footer)
                    .contentTransition(.opacity)
            }
        }
    }

    /// What's downloaded: a page of its own on iPhone; on the Mac, the sidebar's Downloads.
    @ViewBuilder
    private var downloadedRow: some View {
        #if os(iOS)
        NavigationLink {
            DownloadsPage()
        } label: {
            LabeledContent("Downloaded", value: LocalFormat.bytes(music.downloads.totalBytes))
        }
        #else
        LabeledContent("Downloaded") {
            HStack(spacing: SettingsSpacing.row) {
                // A size of nothing reads as a fault, not a fact.
                if music.downloads.totalBytes > 0 {
                    Text(LocalFormat.bytes(music.downloads.totalBytes))
                        .foregroundStyle(.secondary)
                }
                Button("Show Downloads") {
                    model.sidebarSelection = .downloads
                    MainWindow.bringForward(openWindow: openWindow)
                }
            }
        }
        #endif
    }

    // MARK: - Tracks Radio

    private var radioSection: some View {
        #if os(iOS)
        Section {
            radioRows
        } header: {
            Text("Tracks Radio")
        } footer: {
            if isRadioOn, hasOwnMusic, radioDownloadsFirst,
               let footer = PlaySettingsWords.deleteAfterPlayingFooter(radioDeletesAfterPlaying) {
                Text(footer)
                    .contentTransition(.opacity)
            }
        }
        #else
        // The Mac says it under the switch instead of in a footer.
        Section {
            radioRows
        } header: {
            Text("Tracks Radio")
        }
        #endif
    }

    @ViewBuilder
    private var radioRows: some View {
        SettingsSwitch("Show Tracks Radio", isOn: $isRadioOn)
        if isRadioOn {
            tuningRows
            if hasOwnMusic {
                SettingsSwitch("Downloaded Songs First", isOn: $radioDownloadsFirst)
                if radioDownloadsFirst {
                    SettingsSwitch(
                        "Delete After Playing",
                        detail: PlaySettingsWords.deleteAfterPlayingFooter(radioDeletesAfterPlaying).map { Text($0) },
                        isOn: $radioDeletesAfterPlaying
                    )
                }
            }
        }
    }

    /// The tuner, pushed on iPhone as Settings rows are; on the Mac, its sheet, with the time
    /// of day the tuner covers on iPhone.
    @ViewBuilder
    private var tuningRows: some View {
        #if os(iOS)
        NavigationLink {
            RadioTuner()
        } label: {
            LabeledContent("Tune Tracks Radio", value: RadioTuning(stored: storedTuning).shortSummary)
        }
        #else
        SettingsDetailRow(title: Text("Tuning"), detail: Text(RadioTuning(stored: storedTuning).summary)) {
            Button("Tune…") { showsTuner = true }
        }
        SettingsSwitch(
            "Follow the Time of Day",
            detail: Text(RadioMomentWords.timeDetail(radioFollowsTime)),
            isOn: $radioFollowsTime
        )
        .onChange(of: radioFollowsTime) {
            Task { await model.player.retuneTracksRadio() }
        }
        if radioFollowsTime {
            SettingsDetailRow(title: Text("Through the Day"), detail: Text(RadioDayWords.summary(RadioDay(stored: storedRadioDay)))) {
                Button("Customize…") { showsRadioDay = true }
            }
        }
        #endif
    }

    // MARK: - Around Tracks

    private var aroundSection: some View {
        Section {
            Picker("Open To", selection: $openingTab) {
                ForEach(OpeningTab.allCases) { tab in
                    Text(PlaySettingsWords.openingName(tab)).tag(tab)
                }
            }
            Picker("Play Songs In", selection: $songDestination) {
                ForEach(SongDestination.allCases) { destination in
                    Text(PlaySettingsWords.destinationName(destination)).tag(destination)
                }
            }
        } header: {
            Text("Around Tracks")
        } footer: {
            if let footer = PlaySettingsWords.destinationFooter(songDestination) {
                Text(footer)
                    .contentTransition(.opacity)
            }
        }
    }

    // MARK: - Content

    private var contentSection: some View {
        Section {
            SettingsSwitch("Explicit Songs", isOn: $allowsExplicit)
        } header: {
            Text("Content")
        }
    }

    // MARK: - Layout

    private var layoutSection: some View {
        Section {
            #if os(iOS)
            NavigationLink {
                PlayLayoutList()
                    .navigationTitle("Edit Play Tab")
                    .toolbarTitleDisplayMode(.inline)
            } label: {
                LabeledContent("Edit Play Tab", value: PlaySettingsWords.layoutValue(layout))
            }
            #else
            if let detail = PlaySettingsWords.layoutDetail(layout) {
                SettingsDetailRow(title: Text("Sections"), detail: Text(detail)) {
                    Button("Edit Listen Now…") { editsLayout = true }
                }
            } else {
                LabeledContent("Sections") {
                    Button("Edit Listen Now…") { editsLayout = true }
                }
            }
            #endif
        } header: {
            Text("Layout")
        }
    }

    /// Places `-TracksSettingsScroll` can open the iPhone page at.
    private enum DebugScroll: String {
        case radio, mixes, driving
    }

    // MARK: - iPhone only

    #if os(iOS)
    /// Apple Music is a source, or nothing is yet: its Offline Mode and crossfades apply.
    private var hasAppleMusic: Bool { model.playerSources.isEmpty || model.playerSources.contains(.appleMusic) }

    private var offlineSection: some View {
        Section {
            Toggle("Offline Mode", isOn: $isOfflineModeOn)
            if downloads.hasLoaded {
                LabeledContent("Downloaded Songs") {
                    Text(downloads.songs.count, format: .number)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Offline")
        }
        .task { await downloads.loadIfNeeded() }
    }

    /// Louder at Speed's row, saying where it stands, pushing its own page.
    private var drivingSection: some View {
        let standing = SpeedVolume.shared.standing(motion: model.player.drive.access, isAppleMusic: !model.player.setsOwnLevel)
        return Section {
            NavigationLink {
                SpeedVolumePage()
            } label: {
                LabeledContent("Louder at Speed", value: SpeedVolumeWords.rowValue(standing))
            }
        } header: {
            Text("Driving")
        }
    }

    private var shakeSection: some View {
        Section {
            Toggle("Shake to Play", isOn: $shakeToPlay)
        } footer: {
            if let footer = PlaySettingsWords.shakeFooter(shakeToPlay) {
                Text(footer)
                    .contentTransition(.opacity)
            }
        }
    }

    private var transitionSection: some View {
        Section {
            Picker("Song Transitions", selection: $transition) {
                ForEach(SongTransition.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            if transition == .crossfade {
                SettingsSliderRow(
                    title: "Crossfade Length",
                    value: $crossfadeSeconds,
                    range: PlayPreferences.crossfadeRange,
                    step: 1,
                    minimumLabel: Text(Self.seconds(PlayPreferences.crossfadeRange.lowerBound)),
                    maximumLabel: Text(Self.seconds(PlayPreferences.crossfadeRange.upperBound)),
                    describe: Self.seconds
                )
            }
        } header: {
            Text("Transitions")
        } footer: {
            if let footer = PlaySettingsWords.transitionFooter(transition) {
                Text(footer)
                    .contentTransition(.opacity)
            }
        }
    }

    /// "6 sec": short enough for the ends of the slider and its value.
    static func seconds(_ value: Double) -> String {
        Duration.seconds(value).formatted(.units(allowed: [.seconds], width: .abbreviated))
    }
    #endif
}

private extension View {
    /// A place `-TracksSettingsScroll` can scroll the iPhone page to; nothing on the Mac.
    @ViewBuilder
    func debugScrollID(_ id: some Hashable) -> some View {
        #if os(iOS)
        self.id(id)
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Menu pickers at most sizes; at the accessibility sizes, pickers that push a list, since a
/// menu's value truncates beside a long label that already fills the row.
private struct AccessiblePickers: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            content.pickerStyle(.navigationLink)
        } else {
            content
        }
    }
}
#endif
