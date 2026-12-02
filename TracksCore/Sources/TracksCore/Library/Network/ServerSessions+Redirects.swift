import Foundation

extension ServerSessions {
    /// Whether a task's last request stayed on the server its first went to. A background
    /// session follows redirects without asking its delegate, so a download is checked once
    /// it has finished, and what another host sent is never kept.
    public static func stayedOnServer(_ task: URLSessionTask) -> Bool {
        guard let original = task.originalRequest?.url else { return false }
        return isSameOrigin(original, task.currentRequest?.url ?? original)
    }
}
