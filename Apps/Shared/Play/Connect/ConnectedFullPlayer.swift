import SwiftUI
import TracksCore

/// Where a song on another device or a speaker is playing, for the top of its full player.
struct ConnectedPlace: Equatable {
    let name: String
    let symbol: String
}

/// The full player for music playing somewhere else: another of your devices, or one of your
/// servers' speakers. The same cover, background and type as this device's own player, with
/// where it's playing said at the top. What's particular to each (the transport, the speaker's
/// volume, Up Next) comes from ``RemoteFullPlayer`` and ``SpeakerFullPlayer``.
///
/// The Mac lays it out across the window, the cover beside a column; the iPhone stacks it, as
/// its own Now Playing does, grown from the mini player and pulled down to close.
struct ConnectedFullPlayer<Status: View, Controls: View, UpNext: View, MenuItems: View>: View {
    let track: PlayerTrack?
    let place: ConnectedPlace
    let isPlaying: Bool
    /// Waiting on a skip: the song on show is on its way out.
    let isSkipping: Bool
    @Binding var showsUpNext: Bool
    /// How much taller than the Mac's least column the controls need.
    var columnExtra: CGFloat = 0
    let close: () -> Void
    /// Where Go to Album and the like lead on the iPhone, once the player has closed. The Mac
    /// opens them in its window.
    var onNavigate: ((NowPlayingDestination) -> Void)?
    @ViewBuilder let status: (PlayerTrack) -> Status
    @ViewBuilder let controls: (PlayerTrack) -> Controls
    @ViewBuilder let upNext: (PlayerTrack) -> UpNext
    @ViewBuilder let menuItems: () -> MenuItems

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openPlayRoute) private var openPlayRoute
    @Environment(\.isOnScreen) private var isOnScreen
    @AppStorage(NowPlayingBackground.storageKey) private var background = NowPlayingBackground.defaultValue
    @State private var tint: Color?
    @State private var bleed: CoverBleed?
    @State private var fillsHeight = false
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isOpening = true
    @State private var topBarHeight: CGFloat = 0
    @State private var detailsHeight: CGFloat = 0
    @State private var controlsHeight: CGFloat = 0
    #endif

    var body: some View {
        ZStack {
            Color.clear
            if let track {
                content(track)
                    .modifier(ChromeFade())
                    .environment(\.colorScheme, ink(Self.bodyEdge).colorScheme)
                    .foregroundStyle(.primary)
                    .tint(.primary)
                    #if os(iOS)
                    // Where Music stops growing its player too.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    #endif
            }
        }
        .nowPlayingBackdrop(cover: track?.cover, tint: tint, isPlaying: isPlaying, style: backdropStyle)
        #if os(iOS)
        .nowPlayingPresentation(yields: showsUpNext, cover: track?.cover, isFullCover: isFullCover, sinks: sinks)
        #endif
        .coverTint(of: track?.cover, into: $tint)
        .task(id: track?.cover) {
            guard let cover = track?.cover else { return }
            let art = await BackdropArtStore.shared.art(for: cover)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                bleed = art?.bleed
                fillsHeight = art?.fillsHeight ?? false
            }
        }
        #if os(iOS)
        .background { StatusBarInk(scheme: ink(.top).colorScheme) }
        // While the player slides up, a moving background drawn every frame held the opening
        // back; it starts once the player is up.
        .environment(\.isOnScreen, isOnScreen && !isOpening)
        .task {
            try? await Task.sleep(for: .seconds(0.6))
            isOpening = false
        }
        #else
        .onExitCommand(perform: close)
        #endif
    }

    private var isFullCover: Bool { background == .fullCover }

    private var backdropStyle: NowPlayingBackground? {
        #if os(iOS)
        background
        #else
        nil
        #endif
    }

    /// Music's gesture: the cover sinks back while paused. Full Cover's cover is the
    /// background itself, which stays put.
    private var sinks: Bool { !isPlaying && !reduceMotion && !isFullCover }

    /// The edge the controls stand over: beside the cover on the Mac, under it on the iPhone.
    private static var bodyEdge: CoverBleed.Edge {
        #if os(iOS)
        .bottom
        #else
        .trailing
        #endif
    }

    /// The type past one of Full Cover's edges: dark on a light one. White on every other
    /// background, and on Full Cover's colour while Up Next is up.
    private func ink(_ edge: CoverBleed.Edge) -> CoverBleed.Ink {
        guard isFullCover, !showsUpNext, let bleed else { return .light }
        return bleed.ink(edge)
    }

    private func navigate(_ destination: NowPlayingDestination) {
        close()
        if let onNavigate {
            onNavigate(destination)
            return
        }
        switch destination {
        case .play(let route): openPlayRoute(route)
        case .stats(let route): openPlayRoute(.stats(route))
        }
    }

    // MARK: - Top bar

    private var placeLine: some View {
        VStack(spacing: 1) {
            Text("Playing On")
                #if os(iOS)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.6))
                #else
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                #endif
                .textCase(.uppercase)
            Text("\(Image(systemName: place.symbol)) \(place.name)")
                #if os(iOS)
                .font(.footnote.weight(.semibold))
                #else
                .font(.headline)
                #endif
                .lineLimit(1)
        }
        .padding(.horizontal, isFullCover ? Self.placeInset : 0)
        .padding(.vertical, isFullCover ? 6 : 0)
        .glassEffect(isFullCover ? .regular : .identity, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private static var placeInset: CGFloat {
        #if os(iOS)
        14
        #else
        16
        #endif
    }

    private func menu(_ track: PlayerTrack) -> some View {
        Menu("More", systemImage: "ellipsis") {
            NowPlayingMenuItems(track: track, onNavigate: navigate, showsFavorite: false)
            Divider()
            menuItems()
        }
    }

    // MARK: - Cover

    private func coverDecoration(_ view: some View) -> some View {
        view
            .shadow(color: .black.opacity(isFullCover ? 0 : sinks ? 0.2 : 0.4), radius: sinks ? 14 : 30, y: sinks ? 6 : 16)
            .scaleEffect(sinks ? Self.sunkScale : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.2), value: sinks)
            .accessibilityHidden(true)
    }

    private static var sunkScale: CGFloat {
        #if os(iOS)
        0.82
        #else
        0.88
        #endif
    }

    private func titleBlock(_ track: PlayerTrack) -> some View {
        NowPlayingTitleMenu(track: track, onNavigate: navigate) {
            VStack(alignment: .leading, spacing: Self.titleSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(track.title)
                        #if os(iOS)
                        .font(.title2.bold())
                        #else
                        .font(.system(size: 28, weight: .bold))
                        #endif
                        .lineLimit(2)
                    if track.isExplicit {
                        ExplicitBadge()
                    }
                }
                Text(track.artistName)
                    #if os(iOS)
                    .font(.title3)
                    #else
                    .font(.title2)
                    #endif
                    .foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help("Go to Album or Artist")
    }

    private static var titleSpacing: CGFloat {
        #if os(iOS)
        3
        #else
        4
        #endif
    }
}

// MARK: - Mac

#if os(macOS)
extension ConnectedFullPlayer {
    private func content(_ track: PlayerTrack) -> some View {
        VStack(spacing: 0) {
            topBar(track)
                .environment(\.colorScheme, ink(.top).colorScheme)
            GeometryReader { proxy in
                let cap: CGFloat = isFullCover && fillsHeight ? .infinity : 480
                let side = max(220, min(cap, proxy.size.height - 40, proxy.size.width - FullPlayer.column - FullPlayer.gap - 96))
                HStack(alignment: .center, spacing: FullPlayer.gap) {
                    cover(track, side: side)
                    Group {
                        if showsUpNext {
                            upNext(track)
                        } else {
                            details(track)
                        }
                    }
                    .frame(width: FullPlayer.column)
                    .frame(height: max(min(side, 480), FullPlayer.columnHeight + columnExtra))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 32)
        }
        .padding(.bottom, 32)
        .ignoresSafeArea(edges: .top)
    }

    private func topBar(_ track: PlayerTrack) -> some View {
        ZStack {
            placeLine
            HStack {
                Button("Exit Full Player", systemImage: "chevron.down", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(BarIconButtonStyle(diameter: 34))
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Exit Full Player (Esc)")
                Spacer()
                menu(track)
                    .labelStyle(.iconOnly)
                    .menuStyle(.button)
                    .buttonStyle(BarIconButtonStyle(diameter: 34))
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
            }
        }
        .padding(.horizontal, FullPlayer.barInset)
        .padding(.top, FullPlayer.barInset)
        .padding(.bottom, 12)
    }

    private func cover(_ track: PlayerTrack, side: CGFloat) -> some View {
        coverDecoration(
            Group {
                if isFullCover {
                    Color.clear.frame(width: side, height: side)
                } else {
                    CoverImage(cover: track.cover, size: side)
                }
            }
            .backdropFocus()
        )
    }

    private func details(_ track: PlayerTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                titleBlock(track)
                status(track)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isSkipping ? 0.5 : 1)
            .animation(.easeOut(duration: 0.2), value: isSkipping)

            Spacer(minLength: 24)

            controls(track)
        }
    }
}
#endif

// MARK: - iPhone

#if os(iOS)
extension ConnectedFullPlayer {
    private func content(_ track: PlayerTrack) -> some View {
        GeometryReader { proxy in
            let bottomInset = max(8, proxy.safeAreaInsets.bottom - 14)
            VStack(spacing: 0) {
                topBar(track)
                    // Clear of an iPad window's controls, which sit in its top leading corner.
                    .padding(.leading, proxy.containerCornerInsets.topLeading.width)
                    .environment(\.colorScheme, ink(.top).colorScheme)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { topBarHeight = $0 }
                if showsUpNext {
                    upNext(track)
                        .transition(.opacity)
                } else {
                    Spacer(minLength: 12)
                    cover(track, in: proxy, bottomInset: bottomInset)
                    Spacer(minLength: 20)
                    VStack(alignment: .leading, spacing: 4) {
                        titleBlock(track)
                        status(track)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(isSkipping ? 0.6 : 1)
                    .animation(Design.Motion.reduced(Design.Motion.fade, reduceMotion: reduceMotion), value: isSkipping)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { detailsHeight = $0 }
                }
                Spacer(minLength: 16)
                controls(track)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { controlsHeight = $0 }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, bottomInset)
            .frame(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.bottom, alignment: .top)
        }
    }

    private func topBar(_ track: PlayerTrack) -> some View {
        ZStack {
            placeLine
                .padding(.horizontal, 56)
            HStack {
                Button("Close", systemImage: "chevron.down", action: close)
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .glassEffect(isFullCover ? .regular.interactive() : .identity, in: .circle)
                Spacer()
                menu(track)
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .glassEffect(isFullCover ? .regular.interactive() : .identity, in: .circle)
                    .menuOrder(.fixed)
            }
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
    }

    /// As big as the screen allows once the title and controls have their room, which they
    /// need more of at the larger text sizes.
    private func cover(_ track: PlayerTrack, in proxy: GeometryProxy, bottomInset: CGFloat) -> some View {
        let share = verticalSizeClass == .compact ? 0.5 : 0.44
        let room = proxy.size.height + proxy.safeAreaInsets.bottom - bottomInset
            - topBarHeight - detailsHeight - controlsHeight - 48
        let side = max(0, min(proxy.size.width - 56, proxy.size.height * share, room, 420))
        // Full Cover's is the screen's width, its top tucked under the top bar as on this
        // device's own player.
        let lift = (proxy.size.width * 0.07).rounded()
        return coverDecoration(
            Group {
                if isFullCover {
                    Color.clear
                        .frame(width: proxy.size.width, height: max(0, min(proxy.size.width, room + lift)))
                        .backdropFocus()
                        .padding(.top, -lift)
                } else {
                    CoverImage(cover: track.cover, size: side)
                        .frame(width: side, height: side)
                        .coverHandoffSource()
                }
            }
            .backdropFocus(isFullCover ? .none : .bounds)
            .opacity(isSkipping ? 0.6 : 1)
            .animation(Design.Motion.reduced(Design.Motion.fade, reduceMotion: reduceMotion), value: isSkipping)
        )
        .frame(maxWidth: .infinity)
    }
}
#endif

/// Fades the controls with the iPhone's handoff, as the player moves into the mini player.
private struct ChromeFade: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.modifier(NowPlayingChromeFade())
        #else
        content
        #endif
    }
}

// MARK: - Up Next

/// A song coming up somewhere else, as Up Next lists it.
struct ConnectedSong: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let cover: CoverArt
    let duration: TimeInterval?
    /// Plays it now when tapped, on a speaker that can jump to it.
    let jumpID: String?
}

/// What's coming up on another device or a speaker. Read only, except that a speaker that
/// can jump to a song plays it when it's tapped.
struct ConnectedUpNext: View {
    enum Content: Equatable {
        case loading
        case songs([ConnectedSong])
        case failed
    }

    let track: PlayerTrack
    let content: Content
    var onJump: ((ConnectedSong) -> Void)?
    let done: () -> Void
    @State private var jumps = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            HStack(spacing: 12) {
                CoverImage(cover: track.cover, size: 56)
                    .coverHandoffSource()
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.headline).lineLimit(1)
                    Text(track.artistName).font(.subheadline).foregroundStyle(.primary.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .padding(.top, 20)
            Text("Playing Next")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            #else
            HStack {
                Text("Up Next")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            #endif
            list
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .sensoryFeedback(Design.Haptic.start, trigger: jumps)
    }

    @ViewBuilder
    private var list: some View {
        switch content {
        case .loading:
            Color.clear
        case .failed:
            Text("Couldn't Load Up Next")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .songs(let songs) where songs.isEmpty:
            Text("Nothing Up Next")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .songs(let songs):
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(songs) { song in
                        row(song)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }

    @ViewBuilder
    private func row(_ song: ConnectedSong) -> some View {
        let label = HStack(spacing: 12) {
            CoverImage(cover: song.cover, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.body).lineLimit(1)
                Text(song.artist).font(.subheadline).foregroundStyle(.primary.opacity(0.65)).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let duration = song.duration, duration.isFinite, duration > 0 {
                Text(verbatim: Scrubber.format(duration))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.55))
            }
        }
        .padding(.vertical, 6)
        .contentShape(.rect)

        if let onJump, song.jumpID != nil {
            Button {
                jumps += 1
                onJump(song)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityHint("Plays it now")
        } else {
            label
                .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Shared controls

/// Up Next's button, lit while it's up: a white circle on the iPhone, as Music's is; the bar's
/// soft circle on the Mac.
struct ConnectedUpNextToggle: View {
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : Self.motion) { isOn.toggle() }
        } label: {
            #if os(iOS)
            Image(systemName: "list.bullet")
                .font(.title3)
                .foregroundStyle(isOn ? AnyShapeStyle(Color(uiColor: .systemBackground)) : AnyShapeStyle(.primary.opacity(0.7)))
                .frame(width: 40, height: 40)
                .background(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isOn)
            #else
            Label("Up Next", systemImage: "list.bullet")
            #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        .sensoryFeedback(Design.Haptic.choice, trigger: isOn)
        #else
        .labelStyle(.iconOnly)
        .buttonStyle(BarIconButtonStyle(diameter: 36, isOn: isOn, onStyle: .backed))
        .help("Up Next")
        #endif
        .accessibilityLabel(isOn ? Text("Hide Up Next") : Text("Up Next"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private static var motion: Animation {
        #if os(iOS)
        PlayMotion.panel
        #else
        .smooth(duration: 0.3)
        #endif
    }
}

/// What the transport can do for the music somewhere else, and does when pressed.
struct ConnectedTransportModel {
    var isPlaying: Bool
    var canPause = true
    var canSkip = true
    var canSkipBack = true
    var canSkipForward = true
    /// Asked to play, and the music's still coming.
    var isBusy = false
    var shuffle: Bool?
    var repeatMode: TracksideSpeaker.Repeat?
    /// Where it plays, said after Play and Pause to VoiceOver.
    var placeName: String
    var playPause: () -> Void
    var previous: () -> Void
    var next: () -> Void
    var toggleShuffle: () -> Void = {}
    var cycleRepeat: () -> Void = {}

    var hasModes: Bool { shuffle != nil || repeatMode != nil }
}

/// Shuffle, previous, play or pause, next and repeat, each only where there's one, sent to
/// where the music is and drawn as this device's own transport. The press shows at once, and
/// on the iPhone is felt; the music answers a moment later.
struct ConnectedTransport: View {
    let model: ConnectedTransportModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousPresses = 0
    @State private var nextPresses = 0
    @State private var playPresses = 0
    @State private var modePresses = 0

    var body: some View {
        buttons
            #if os(iOS)
            .sensoryFeedback(.impact(weight: .medium, intensity: 0.8), trigger: playPresses)
            .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: previousPresses)
            .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: nextPresses)
            #endif
            .sensoryFeedback(Design.Haptic.choice, trigger: modePresses)
    }

    private var playSymbol: String { model.isPlaying ? "pause.fill" : "play.fill" }

    private var repeatSymbol: String { model.repeatMode == .one ? "repeat.1" : "repeat" }

    private var repeatIsOn: Bool { model.repeatMode == .all || model.repeatMode == .one }

    private var repeatValue: Text {
        model.repeatMode == .one ? Text("One") : model.repeatMode == .all ? Text("All") : Text("Off")
    }

    private func pressPlay() {
        playPresses += 1
        model.playPause()
    }

    private func pressPrevious() {
        previousPresses += 1
        model.previous()
    }

    private func pressNext() {
        nextPresses += 1
        model.next()
    }

    private func pressShuffle() {
        modePresses += 1
        model.toggleShuffle()
    }

    private func pressRepeat() {
        modePresses += 1
        model.cycleRepeat()
    }

    private var playLabel: some View {
        Image(systemName: playSymbol)
            .font(.system(size: Self.playGlyph))
            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace.magic(fallback: .replace.downUp)))
            #if os(macOS)
            .frame(width: 32)
            #endif
    }

    private func playButton() -> some View {
        Button(action: pressPlay) { playLabel }
            .buttonStyle(Self.playStyle)
            .overlay {
                if model.isBusy {
                    TurningRing(diameter: Self.playDiameter - 4, lineWidth: Self.ringWidth, color: .primary.opacity(0.5))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            .accessibilityHint(Text("On \(model.placeName)"))
            .accessibilityValue(model.isBusy ? Text("Loading") : Text(""))
    }

    private func skipButton(_ direction: SkipArrows.Direction) -> some View {
        let isBack = direction == .backward
        return Button {
            if isBack { pressPrevious() } else { pressNext() }
        } label: {
            SkipArrows(direction: direction, height: Self.skipHeight, trigger: isBack ? previousPresses : nextPresses)
        }
        .buttonStyle(Self.skipStyle)
        .disabled(isBack ? !model.canSkipBack : !model.canSkipForward)
        .help(isBack ? "Previous (⌘←)" : "Next (⌘→)")
        .accessibilityLabel(isBack ? "Previous" : "Next")
    }
}

#if os(macOS)
extension ConnectedTransport {
    private static let playGlyph: CGFloat = 30
    private static let playDiameter: CGFloat = 56
    private static let ringWidth: CGFloat = 2
    private static let skipHeight: CGFloat = 17
    private static var playStyle: BarIconButtonStyle { BarIconButtonStyle(diameter: 56) }
    private static var skipStyle: BarIconButtonStyle { BarIconButtonStyle(diameter: 44) }

    private var buttons: some View {
        HStack(spacing: model.hasModes ? 22 : 28) {
            if let shuffle = model.shuffle {
                Button(action: pressShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(BarIconButtonStyle(diameter: 32, isOn: shuffle, onStyle: .backed))
                .help(shuffle ? "Turn Off Shuffle" : "Shuffle")
                .accessibilityLabel("Shuffle")
                .accessibilityValue(Text(shuffle ? "On" : "Off"))
            }
            if model.canSkip {
                skipButton(.backward)
            }
            if model.canPause {
                playButton()
            }
            if model.canSkip {
                skipButton(.forward)
            }
            if model.repeatMode != nil {
                Button(action: pressRepeat) {
                    Image(systemName: repeatSymbol)
                        .font(.system(size: 15, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(BarIconButtonStyle(diameter: 32, isOn: repeatIsOn, onStyle: .backed))
                .help("Repeat")
                .accessibilityLabel("Repeat")
                .accessibilityValue(repeatValue)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
#else
extension ConnectedTransport {
    private static let playGlyph: CGFloat = 44
    private static let playDiameter: CGFloat = 84
    private static let ringWidth: CGFloat = 2.5
    private static let skipHeight: CGFloat = 24
    private static var playStyle: PlayerButtonStyle { PlayerButtonStyle(diameter: 84) }
    private static var skipStyle: PlayerButtonStyle { PlayerButtonStyle(diameter: 68) }

    private var buttons: some View {
        HStack {
            modeButton(isShuffle: true)
            Spacer()
            if model.canSkip {
                skipButton(.backward)
                Spacer()
            }
            if model.canPause {
                playButton()
            }
            if model.canSkip {
                Spacer()
                skipButton(.forward)
            }
            Spacer()
            modeButton(isShuffle: false)
        }
    }

    /// Shuffle or repeat, lit while on, as Music's are; a space of the same size where there's
    /// neither, so the transport stays centred.
    @ViewBuilder
    private func modeButton(isShuffle: Bool) -> some View {
        let isOn = isShuffle ? model.shuffle : model.repeatMode.map { _ in repeatIsOn }
        if let isOn {
            Button {
                if isShuffle { pressShuffle() } else { pressRepeat() }
            } label: {
                Image(systemName: isShuffle ? "shuffle" : repeatSymbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(Color(uiColor: .systemBackground)) : AnyShapeStyle(.primary.opacity(0.7)))
                    .frame(width: 34, height: 34)
                    .background(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear), in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(reduceMotion ? nil : Design.Motion.press, value: isOn)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isShuffle ? Text("Shuffle") : Text("Repeat"))
            .accessibilityValue(isShuffle ? Text(isOn ? "On" : "Off") : repeatValue)
        } else {
            Color.clear.frame(width: 44, height: 44)
        }
    }
}
#endif
