import AVFoundation
import UIKit

final class Observers {
    var tokens: [NSObjectProtocol] = []

    func risky(item: AVPlayerItem) {
        let center = NotificationCenter.default
        // ruleid: main-queue-framework-observer
        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in })
        // ruleid: main-queue-framework-observer
        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: OperationQueue.main) { _ in })
        // ruleid: main-queue-framework-observer
        tokens.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main, using: { _ in }))
        // ruleid: main-queue-framework-observer
        tokens.append(center.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in })
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            // ruleid: main-queue-framework-observer
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in })
        }
    }

    func fine(item: AVPlayerItem) {
        let center = NotificationCenter.default
        // ok: main-queue-framework-observer
        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil) { _ in
            Task { @MainActor in }
        })
        // ok: main-queue-framework-observer
        tokens.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in })
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
            // ok: main-queue-framework-observer
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in })
        }
        // ok: main-queue-framework-observer
        tokens.append(center.addObserver(forName: .appSpecific, object: nil, queue: .main) { _ in })
    }
}
