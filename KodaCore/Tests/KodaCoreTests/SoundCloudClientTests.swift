import Foundation
import Testing
@testable import KodaCore

/// Synthetic responses only. No account session or write ever reaches a live service.
private final class SoundCloudFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "api-v2.soundcloud.com" else {
            client?.urlProtocol(self, didFailWithError: SoundCloudError.incomplete); return
        }
        let owner: [String: Any] = ["kind": "user", "id": 7, "username": "Fixture", "permalink_url": "https://soundcloud.com/fixture", "likes_count": 1450]
        func track(_ id: Int) -> [String: Any] {
            ["kind": "track", "id": id, "title": "Song \(id)", "user": ["username": "Fixture Artist"], "duration": 120000]
        }
        var response: Any = owner, status = 200
        if request.httpMethod == "PUT" || request.httpMethod == "DELETE" {
            status = request.value(forHTTPHeaderField: "Authorization") == "OAuth fixture-session" && url.path == "/users/7/track_likes/42" ? 204 : 401
            response = [:]
        } else if url.path == "/users/7/track_likes" {
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "offset" })?.value.flatMap(Int.init) ?? 0
            if request.value(forHTTPHeaderField: "X-Fixture") == "partial", offset > 0 { status = 503; response = [:] }
            else {
                var rows = (offset..<min(1443, offset + 200)).map { ["track": track($0 + 1)] }
                if offset > 0 { rows.insert(["track": track(offset)], at: 0) }
                let next: Any = request.value(forHTTPHeaderField: "X-Fixture") == "foreign"
                    ? "https://evil.test/users/7/track_likes" : offset + 200 < 1443
                    ? "https://api-v2.soundcloud.com/users/7/track_likes?offset=\(offset + 200)" : NSNull()
                response = ["collection": rows, "next_href": next]
            }
        } else if url.path == "/tracks/42" || url.path == "/tracks/43" {
            response = ["id": 42, "policy": url.path.hasSuffix("43") ? "SNIP" : "ALLOW", "duration": 120000,
                "media": ["transcodings": [
                    ["url": "https://api-v2.soundcloud.com/stream-low", "preset": "mp3_128k", "format": ["protocol": "progressive", "mime_type": "audio/mpeg"]],
                    ["url": "https://api-v2.soundcloud.com/stream-high", "preset": "aac_256k", "format": ["protocol": "hls", "mime_type": "audio/mp4"]]
                ]]]
        } else if url.path == "/stream-high" { response = ["url": "https://playback.media-streaming.soundcloud.cloud/full.m3u8"] }
        else if url.path == "/stream-low" { response = ["url": "https://cf-media.sndcdn.com/full.mp3"] }
        let bytes = status == 204 ? Data() : (try! JSONSerialization.data(withJSONObject: response))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct SoundCloudClientTests {
    private func client(_ scenario: String = "") -> SoundCloudClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SoundCloudFixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": scenario]
        return SoundCloudClient(token: "fixture-session", session: URLSession(configuration: config), clientID: "fixture-client-id")
    }

    @Test func everyLikePageIsReadWithoutDuplicatingBoundarySongs() async throws {
        let snapshot = try await client().likes()
        #expect(snapshot.songs.count == 1443)
        #expect(snapshot.songs.last?.id == "sc:1443")
        #expect(snapshot.profile.reportedLikes == 1450)
    }
    @Test func partialAndForeignPaginationThrowRatherThanReturningASnapshot() async {
        await #expect(throws: (any Error).self) { try await client("partial").likes() }
        await #expect(throws: SoundCloudError.self) { try await client("foreign").likes() }
    }
    @Test func accountWritesUseOnlyTheChosenTrackAndAccount() async throws {
        let api = client()
        try await api.setLiked(trackID: "42", userID: "7", liked: true)
        try await api.setLiked(trackID: "42", userID: "7", liked: false)
        await #expect(throws: SoundCloudError.self) { try await api.setLiked(trackID: "bad/path", userID: "7", liked: true) }
    }
    @Test func bestAvailableAndDataSaverResolveDifferentSupportedRenditions() async throws {
        let api = client(), song = Song(id: "sc:42", title: "Fixture", artistLine: "Artist")
        let best = try await api.stream(for: song)
        let light = try await api.stream(for: song, quality: .dataSaver)
        #expect(best.isHLS)
        #expect(best.url.path.hasSuffix("full.m3u8"))
        #expect(!light.isHLS && light.isDataSaver)
        await #expect(throws: SoundCloudError.self) { try await api.stream(for: Song(id: "sc:43", title: "Preview", artistLine: "Artist")) }
    }
}
