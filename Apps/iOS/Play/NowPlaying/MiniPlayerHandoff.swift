import SwiftUI

extension View {
    /// Ties a mini player's row to the full player, as this iPhone's own mini player is: the
    /// player grows from its cover and lands back in it, and pushing the row up opens the
    /// player under the finger.
    /// - Parameter coverSide: the cover's side, at the row's leading edge.
    func miniPlayerHandoff(coverSide: CGFloat) -> some View {
        modifier(MiniPlayerHandoff(coverSide: coverSide))
    }
}

private struct MiniPlayerHandoff: ViewModifier {
    let coverSide: CGFloat
    @State private var handoff = PlayerHandoff.shared
    @State private var opensUnderFinger = false
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: coverFrame(in: proxy), initial: true) { _, frame in
                            handoff.placeMini(cover: frame, owner: owner)
                        }
                        .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                            handoff.placeMini(bar: frame, owner: owner)
                        }
                }
            }
            .gesture(PanGesture(onChanged: { pushUp($0, hasEnded: false) }, onEnded: { pushUp($0, hasEnded: true) }))
            .onDisappear { handoff.releaseMini(owner: owner) }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.5), trigger: handoff.landings)
    }

    /// The cover's place on the screen: at the row's leading edge, centred in its height.
    private func coverFrame(in proxy: GeometryProxy) -> CGRect {
        let row = proxy.frame(in: .global)
        return CGRect(x: row.minX + 12, y: row.midY - coverSide / 2, width: coverSide, height: coverSide)
    }

    private func pushUp(_ value: PanGesture.Value, hasEnded: Bool) {
        let height = value.translation.height
        if !hasEnded, !opensUnderFinger {
            // Upward and mostly so: a sideways drag is the row's own.
            guard height < 0, abs(height) > abs(value.translation.width) else { return }
            opensUnderFinger = true
            handoff.beginDrag(fromMiniPlayer: true)
        }
        guard opensUnderFinger else { return }
        if hasEnded {
            opensUnderFinger = false
            handoff.endDrag(translation: height, predicted: value.predictedEndTranslation.height, velocity: value.velocity.height)
        } else {
            handoff.drag(height)
        }
    }
}
