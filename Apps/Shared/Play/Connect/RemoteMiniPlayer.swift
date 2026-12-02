import SwiftUI
import TracksCore

#if os(iOS)
/// The mini player while it's another device's song on show: the song, where it's playing,
/// and its play button. Tapping it opens the full player, grown from the cover, as this
/// iPhone's own mini player does.
struct RemoteMiniPlayer: View {
    let device: NearbyDevices.Device
    let open: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var handoff = PlayerHandoff.shared

    var body: some View {
        let state = model.nearby.shownState(of: device) ?? NearbyState()
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    CoverImage(cover: .url(state.artworkURL, seed: state.album ?? state.title ?? device.name), size: coverSide)
                        .opacity(handoff.hidesMiniCover ? 0 : 1)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(state.title ?? "")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if placement != .inline {
                            Label(device.nameWithSpeakers, systemImage: device.kind.symbol)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(state.title ?? ""), playing on \(device.nameWithSpeakers)"))
            .accessibilityHint("Opens the player")
            RemoteTransport(device: device, state: state, showsPrevious: false)
        }
        .padding(.horizontal, 12)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .miniPlayerHandoff(coverSide: coverSide)
    }

    private var coverSide: CGFloat { placement == .inline ? 26 : 32 }
}
#endif
