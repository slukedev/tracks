import SwiftUI
import AppKit
import TracksCore

/// The songs on this Mac, in the Sources pane: how many, the folder they're in, and a look
/// for new ones.
struct MacDeviceSourceSection: View {
    @Environment(YourMusic.self) private var music

    var body: some View {
        Section {
            LabeledContent("Songs") {
                Text(music.fileTracks.count, format: .number)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(music.fileTracks.count)))
            }
            // A size of nothing reads as a fault, not a fact.
            if music.fileBytes > 0 {
                LabeledContent("Space Used", value: LocalFormat.bytes(music.fileBytes))
            }
            LabeledContent("Music Folder") {
                Button("Show in Finder", action: showMusicFolder)
                    .help(LibraryFolders.music.path(percentEncoded: false))
            }
            LabeledContent("Look for New Songs") {
                if music.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 80)
                } else {
                    Button("Look Now") { Task { await music.scan() } }
                }
            }
        } header: {
            Text(MusicSource.deviceName)
        }
    }

    /// The Music folder in Finder, made first, so there's always somewhere to put songs.
    private func showMusicFolder() {
        let folder = LibraryFolders.music
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}

#if DEBUG
/// A model on sample data. The flag goes in a volatile domain, so it never reaches the real
/// app's defaults, and a preview never opens the real store.
@MainActor
private let previewModel: AppModel = {
    UserDefaults.standard.setVolatileDomain(["TracksDemoData": true], forName: UserDefaults.argumentDomain)
    return AppModel()
}()

#Preview("Sources") {
    SourcesSettingsPage()
        .environment(previewModel)
        .environment(previewModel.player)
        .environment(previewModel.yourMusic)
        .environment(previewModel.lidarr)
}
#endif
