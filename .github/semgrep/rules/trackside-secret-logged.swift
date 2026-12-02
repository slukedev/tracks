import OSLog

struct TracksideMediaToken { let token: String }

final class Client {
    static let log = Logger(subsystem: "app", category: "trackside")
    var mediaToken: TracksideMediaToken?
    var apiKey = ""
    var bearer: String { "Bearer \(apiKey)" }
    let deviceKey = ""

    func leaks(endpoint: Client) {
        // ruleid: trackside-secret-logged
        print("token \(mediaToken?.token ?? "")")
        // ruleid: trackside-secret-logged
        print("key", endpoint.apiKey)
        // ruleid: trackside-secret-logged
        NSLog("device key %@", deviceKey)
        // ruleid: trackside-secret-logged
        Self.log.info("Paired with \(self.bearer, privacy: .public)")
        // ruleid: trackside-secret-logged
        Self.log.debug("token \(String(describing: endpoint.mediaToken), privacy: .public) for a cover")
    }

    func fine(url: URL, error: Error) {
        // ok: trackside-secret-logged
        Self.log.info("Paired with \(self.bearer)")
        // ok: trackside-secret-logged
        Self.log.info("Paired with \(self.apiKey, privacy: .private)")
        // ok: trackside-secret-logged
        Self.log.error("A request failed: \(String(describing: error), privacy: .public)")
        // ok: trackside-secret-logged
        print("Fetched \(url.path)")
    }
}

func neighbours(apiKey: String, status: Int) {
    // ok: trackside-secret-logged
    Client.log.info("key \(apiKey) status \(status, privacy: .public)")
}
