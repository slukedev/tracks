import SwiftUI
import TracksCore

/// The full player for wherever the music is: a speaker's, another device's while it's the one
/// being controlled, this iPhone's otherwise. Sending the music somewhere else with the player
/// open hands one over to the other in place, on a spring that a quick change of mind turns
/// around.
struct MainPlayerView: View {
    let onNavigate: (NowPlayingDestination) -> Void
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The device last shown, still, as it was when it went away.
    @State private var lastDevice: NearbyDevices.Device?

    var body: some View {
        let choice = choice
        ZStack {
            switch choice {
            case .speaker:
                if let address = model.controlledSpeaker {
                    SpeakerFullPlayer(address: address, onNavigate: onNavigate, close: close)
                        // A speaker of its own: another's Up Next and state never carry over.
                        .id(address)
                        .transition(handOver)
                }
            case .remote, .remoteGone:
                if let device = choice == .remote ? model.controlledDevice : lastDevice {
                    RemoteFullPlayer(device: device, isGone: choice == .remoteGone, onNavigate: onNavigate, close: close)
                        .id(device.id)
                        .transition(handOver)
                }
            case .local, .none:
                NowPlayingView(onNavigate: onNavigate)
                    .transition(handOver)
            }
        }
        .animation(reduceMotion ? Design.Motion.fade : .spring(duration: 0.45, bounce: 0.1), value: choice)
        .onChange(of: model.controlledDevice, initial: true) { _, device in
            guard let device else {
                // Kept as it was when it went: still, where it had got to.
                if var state = lastDevice?.state, state.isPlaying {
                    state.position = state.position(at: .now)
                    state.isPlaying = false
                    lastDevice?.state = state
                }
                return
            }
            lastDevice = device
        }
        .onChange(of: model.controlledDeviceID) { _, id in
            if id == nil || id != lastDevice?.id { lastDevice = nil }
        }
        .onChange(of: choice.closesPlayer) { _, closes in
            if closes { PlayerHandoff.shared.close() }
        }
    }

    private var choice: MainPlayerChoice {
        MainPlayerChoice.choose(
            hasSpeaker: model.controlledSpeaker != nil && model.controlledSpeakerNow != nil,
            controlsDevice: model.controlledDeviceID != nil,
            deviceIsHere: model.nearby.devices.contains { $0.id == model.controlledDeviceID },
            deviceHasSong: model.controlledDevice != nil,
            remembersDevice: lastDevice != nil && lastDevice?.id == model.controlledDeviceID,
            hasLocalQueue: player.hasQueue
        )
    }

    private func close() {
        PlayerHandoff.shared.close()
    }

    private var handOver: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96))
    }
}
