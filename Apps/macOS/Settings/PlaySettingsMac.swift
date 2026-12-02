import SwiftUI
import AppKit
import TracksCore

/// Lidarr in the Mac pane: where it stands, and a sheet to connect it or change how it files
/// what Tracks adds. A pane has nowhere to push its page.
struct PlaySettingsLidarrRow: View {
    @Environment(Lidarr.self) private var lidarr
    /// `-TracksLidarrSheet YES` opens the sheet at once, for screenshots.
    @State private var showsLidarr = Self.opensSheet

    private static var opensSheet: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "TracksLidarrSheet")
        #else
        false
        #endif
    }

    var body: some View {
        Section {
            SettingsDetailRow(title: Text("Lidarr"), detail: status) {
                Button(isConnected ? "Settings…" : "Connect…") { showsLidarr = true }
            }
        } header: {
            Text("Requests")
        } footer: {
            Text("Connect Lidarr to add artists and ask for albums from anywhere in Tracks. What Lidarr files, your server plays, and Tracks can download.")
        }
        .sheet(isPresented: $showsLidarr) {
            if isConnected {
                PlaySettingsLidarrSheet()
            } else {
                LidarrConnectForm()
            }
        }
    }

    /// Set up, or answering: sample data's Lidarr answers without a key.
    private var isConnected: Bool {
        if case .connected = lidarr.status { return true }
        return lidarr.isSetUp
    }

    private var status: Text {
        switch lidarr.status {
        case .off: Text("Not connected")
        case .connecting: Text("Connecting…")
        case .connected(let version): Text("Connected · Lidarr \(version)")
        case .wrongKey: Text("The API key was refused").foregroundStyle(.ink(.orange))
        case .failed(let reason): Text(reason).foregroundStyle(.ink(.orange))
        }
    }
}

/// Lidarr's page, in a sheet with its title in the content and Done at its foot.
private struct PlaySettingsLidarrSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SettingsSpacing.tight) {
                Text("Lidarr")
                    .font(.title2.bold())
                Text("How Lidarr files the artists and albums you add from Tracks.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)

            NavigationStack {
                LidarrSettingsPage()
                    .formStyle(.grouped)
                    .toolbar(removing: .title)
            }
            .frame(width: SettingsPaneLayout.sheetWidth, height: 440)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .onExitCommand { dismiss() }
    }
}

#if DEBUG
/// `-TracksAppearance dark` draws the app dark whatever the system's set to, and
/// `-TracksSettingsAnchor` scrolls the pane, for screenshots of it and the sheets it opens.
/// Debug builds only.
enum PlaySettingsScreenshot {
    static var anchor: UnitPoint {
        switch UserDefaults.standard.string(forKey: "TracksSettingsAnchor") {
        case "center": .center
        case "bottom": .bottom
        default: .top
        }
    }

    static func applyAppearance() {
        if UserDefaults.standard.string(forKey: "TracksAppearance") == "dark" {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// A model on sample data. The flag goes in a volatile domain, so it never reaches the real
/// app's defaults, and a preview never opens the real store.
@MainActor
private let previewModel: AppModel = {
    UserDefaults.standard.setVolatileDomain(["TracksDemoData": true], forName: UserDefaults.argumentDomain)
    return AppModel()
}()

#Preview("Play") {
    PlaySettingsPage()
        .environment(previewModel)
        .environment(previewModel.player)
        .environment(previewModel.yourMusic)
        .environment(previewModel.lidarr)
}
#endif
