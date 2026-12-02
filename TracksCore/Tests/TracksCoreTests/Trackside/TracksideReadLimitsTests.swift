import Testing
import Foundation
@testable import TracksCore

/// Answers with no network: an address with a `to` query sends a 302 there, `big.test` sends a
/// body of the length in its `bytes` query, and anything else answers "ok".
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let query = TracksideTesting.query(url)
        if let to = query["to"], let target = URL(string: to) {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client.urlProtocolDidFinishLoading(self)
        } else if url.host() == "big.test" {
            let length = Int(query["bytes"] ?? "") ?? 0
            let headers = query["length"] == "hidden" ? [:] : ["Content-Length": String(length)]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data(repeating: 0x20, count: length))
            client.urlProtocolDidFinishLoading(self)
        } else {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("ok".utf8))
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

@Suite("Reading from a server, within limits")
struct TracksideReadLimitsTests {
    @Test("an answer is read up to 16 MB, and one past it fails whether or not it says its length", arguments: ["shown", "hidden"])
    func bodyCap(length: String) async throws {
        let transport = URLSessionTracksideTransport(session: StubProtocol.session())
        let limit = URLSessionTracksideTransport.maxBodyBytes
        let (data, _) = try await transport.send(URLRequest(url: URL(string: "http://big.test/?bytes=\(limit)&length=\(length)")!))
        #expect(data.count == limit)
        await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
            _ = try await transport.send(URLRequest(url: URL(string: "http://big.test/?bytes=\(limit + 1)&length=\(length)")!))
        }
    }

    @Test("an answer that says it's too long is refused before its body is read")
    func declaredLengthRefusedEarly() async {
        let neverRead = AsyncThrowingStream<UInt8, any Error> {
            Issue.record("the body was read")
            return nil
        }
        await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
            _ = try await URLSessionTracksideTransport.collect(neverRead, expectedLength: 11, limit: 10)
        }
    }

    @Test("a download with the media token that a redirect took to another server isn't kept; one that stayed is", arguments: [
        ("http://redirect.test/api/v1/songs/s1/download", true),
        ("https://redirect.test/api/v1/songs/s1/download", false),
        ("http://redirect.test:8080/api/v1/songs/s1/download", false),
        ("http://evil.example.com/song.mp3", false),
    ])
    func redirects(target: String, kept: Bool) async throws {
        let to = try #require(target.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let task = try await Self.finished(URL(string: "http://redirect.test/api/v1/songs/s1/download?mt=eyJ1Ijoi&to=\(to)")!)
        #expect(task.currentRequest?.url?.absoluteString == target)
        #expect(ServerSessions.mayKeep(task) == kept)
        #expect(ServerSessions.mayFollow(from: task.originalRequest?.url, to: URL(string: target)) == kept)
    }

    @Test("a download without the media token may come from separate storage, as a Subsonic server's can")
    func subsonicStorage() async throws {
        let to = try #require("https://storage.example.com/blob/s1.flac".addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let task = try await Self.finished(URL(string: "http://redirect.test/rest/download?id=s1&t=abc&s=salt&to=\(to)")!)
        #expect(task.currentRequest?.url?.host() == "storage.example.com")
        #expect(ServerSessions.mayKeep(task))
    }

    @Test("a download that wasn't redirected is kept")
    func noRedirect() async throws {
        #expect(ServerSessions.mayKeep(try await Self.finished(URL(string: "http://192.168.1.20:4747/api/v1/songs/s1/download?mt=eyJ1Ijoi")!)))
    }

    /// The task once the session has followed every redirect, as a background session does.
    private static func finished(_ url: URL) async throws -> URLSessionTask {
        let session = StubProtocol.session()
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            let box = TaskBox()
            let task = session.dataTask(with: url) { _, _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: box.task!) }
            }
            box.task = task
            task.resume()
        }
    }
}

private final class TaskBox: @unchecked Sendable {
    var task: URLSessionTask?
}

/// Which requests a network change stops: only those asking with the media token in clear.
@Suite("Media token exposure on a network change")
struct MediaTokenExposureTests {
    @Test("a network change stops plain HTTP requests with the media token, and leaves the rest", arguments: [
        ("http://192.168.1.20:4747/api/v1/songs/s1/download?mt=eyJ1Ijoi", true),
        ("HTTP://nas.local:4747/api/v1/relay/r1/3/index.m3u8?mt=eyJ1Ijoi", true),
        ("http://100.64.0.7:4747/api/v1/songs/s1/stream?format=aac&mt=eyJ1Ijoi", true),
        ("https://tracks.example.com/api/v1/songs/s1/download?mt=eyJ1Ijoi", false),
        ("https://192.168.1.20:4747/api/v1/songs/s1/stream?mt=eyJ1Ijoi", false),
        ("http://192.168.1.20:4040/rest/download?id=s1&t=abc&s=salt", false),
        ("http://192.168.1.20:4747/api/v1/songs/s1/download", false),
        ("file:///var/mobile/Downloads/s1.m4a", false),
    ])
    func decision(address: String, stops: Bool) {
        #expect(MediaTokenExposure.stopsOnNetworkChange(URL(string: address)) == stops)
    }

    @Test("of a mix of downloads and player items, only the exposed ones are picked")
    func picksExposed() {
        let requests: [(key: String, url: URL?)] = [
            ("lan-download", URL(string: "http://192.168.1.20:4747/api/v1/songs/a/download?mt=x")),
            ("remote-download", URL(string: "https://tracks.example.com/api/v1/songs/b/download?mt=x")),
            ("subsonic", URL(string: "http://192.168.1.20:4040/rest/stream?id=c&t=abc&s=salt")),
            ("no-request", nil),
            ("lan-stream", URL(string: "http://nas.local:4747/api/v1/songs/d/stream?mt=x")),
        ]
        #expect(MediaTokenExposure.toStop(requests) == ["lan-download", "lan-stream"])
    }
}
