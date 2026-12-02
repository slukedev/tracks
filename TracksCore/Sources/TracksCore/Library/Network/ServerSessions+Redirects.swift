import Foundation

extension ServerSessions {
    /// Whether a redirect may be followed from `original` to `target`: anywhere for an address
    /// that carries no media token (a Subsonic server may send files from separate storage),
    /// and only to the same server for one that does.
    public static func mayFollow(from original: URL?, to target: URL?) -> Bool {
        !carriesMediaToken(original) || isSameOrigin(original, target)
    }

    /// Whether a finished download may be kept. A background session follows redirects
    /// without asking its delegate, so one that carried the media token is checked once it
    /// has finished, and what another host sent is never kept.
    public static func mayKeep(_ task: URLSessionTask) -> Bool {
        let original = task.originalRequest?.url
        return mayFollow(from: original, to: task.currentRequest?.url ?? original)
    }

    static func carriesMediaToken(_ url: URL?) -> Bool {
        guard let url else { return false }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "mt" } ?? false
    }
}

/// What has to stop when the network changes: anything already asking with the media token
/// over plain HTTP. A stored address would otherwise carry the token, in clear, to whoever
/// answers at it on the next network. Over https the certificate checks or the server's pin
/// still hold it to the server, so it carries on.
public enum MediaTokenExposure {
    /// Whether a request to this address must stop on a network change.
    public static func stopsOnNetworkChange(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "http" && ServerSessions.carriesMediaToken(url)
    }

    /// Of these requests, keyed by anything, the ones to stop.
    public static func toStop<Key>(_ requests: [(key: Key, url: URL?)]) -> [Key] {
        requests.filter { stopsOnNetworkChange($0.url) }.map(\.key)
    }
}
