// Stubs standing in for Foundation and AVFoundation, which the test extractor can't import.
class NSObject {}
protocol NSObjectProtocol {}
struct Notification { struct Name { init(_ raw: String) {} } }
class OperationQueue { static let main = OperationQueue(); init() {} }
class NotificationCenter {
    static let `default` = NotificationCenter()
    func addObserver(forName name: Notification.Name?, object obj: Any?, queue: OperationQueue?, using block: @escaping (Notification) -> Void) -> NSObjectProtocol { fatalError() }
}
class AVPlayerItem { static let didPlayToEndTimeNotification = Notification.Name("x") }
class AVAudioSession {
    static let routeChangeNotification = Notification.Name("x")
    static let interruptionNotification = Notification.Name("x")
    static let mediaServicesWereResetNotification = Notification.Name("x")
}
class UserDefaults { static let didChangeNotification = Notification.Name("x") }
class NSUbiquitousKeyValueStore { static let didChangeExternallyNotification = Notification.Name("x") }
class ProcessInfo { static let thermalStateDidChangeNotification = Notification.Name("x") }
class UIApplication { static let didBecomeActiveNotification = Notification.Name("x") }

final class Observers {
    var tokens: [NSObjectProtocol] = []

    func risky(item: AVPlayerItem) {
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in }) // flagged
        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: OperationQueue.main) { _ in }) // flagged
        tokens.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in }) // flagged
        tokens.append(center.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main) { _ in }) // flagged
        tokens.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in }) // flagged
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in }) // flagged
        }
    }

    func safe(item: AVPlayerItem) {
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil) { _ in })
        tokens.append(center.addObserver(forName: Notification.Name("Custom"), object: nil, queue: .main) { _ in })
        // UIKit posts app lifecycle notifications on the main thread.
        tokens.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in })
        for name in [UIApplication.didBecomeActiveNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in })
        }
        let queue = OperationQueue()
        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: queue) { _ in })
    }
}

extension Notification.Name {
    static let CKAccountChanged = Notification.Name("x")
    static let appSpecific = Notification.Name("x")
}

func globals(center: NotificationCenter) {
    _ = center.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in } // flagged
    _ = center.addObserver(forName: .appSpecific, object: nil, queue: .main) { _ in }
}
