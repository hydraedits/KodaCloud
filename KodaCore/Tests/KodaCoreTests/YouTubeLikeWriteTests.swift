import Foundation
import Testing
@testable import KodaCore

private final class YouTubeLikeFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let scenario = request.value(forHTTPHeaderField: "X-Koda-Fixture") ?? "success"
        let isWrite = request.url!.path.contains("/like/")
        var status = 200
        var body = #"{"responseContext":{"visitorData":"fixture-visitor"}}"#
        if request.url!.path.hasSuffix("/browse"), ["repeat", "truncated"].contains(scenario),
           let url = Bundle.module.url(forResource: "liked-songs", withExtension: "json", subdirectory: "Fixtures"),
           let fixture = try? String(contentsOf: url, encoding: .utf8) {
            body = fixture
        }
        if isWrite {
            #expect(request.httpMethod == "POST")
            let sent = request.httpBody ?? request.httpBodyStream.flatMap { stream -> Data? in
                stream.open(); defer { stream.close() }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(buffer, count: count)
                }
                return data
            }
            let payload = sent.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            #expect((payload?["target"] as? [String: String])?["videoId"] == "fixture-video")
            switch scenario {
            case "failed": body = #"{"status":"STATUS_FAILED"}"#
            case "missing": body = "{}"
            case "dialog": body = #"{"actions":[{"openPopupAction":{"popup":{}}}]}"#
            case "forbidden": status = 403; body = "{}"
            default: body = #"{"status":"STATUS_SUCCEEDED"}"#
            }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct YouTubeLikeWriteTests {
    private func client(_ scenario: String) async -> YouTubeMusic {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [YouTubeLikeFixtureProtocol.self]
        config.httpAdditionalHeaders = ["X-Koda-Fixture": scenario]
        let accounts = AccountSessions()
        await accounts.signIn(AccountSession(profileID: UUID(), cookies: YouTubeCookies(header: "SID=fixture; SAPISID=fixture")))
        return YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: "ytm-write-tests-\(UUID())", accounts: accounts)
    }

    @Test func likesAndUnlikesRequireAnExplicitSuccessfulAcknowledgement() async throws {
        let api = await client("success")
        try await api.setLiked(videoId: "fixture-video", liked: true)
        try await api.setLiked(videoId: "fixture-video", liked: false)
    }

    @Test(arguments: ["failed", "missing", "dialog"])
    func anHTTP200WithoutSuccessCannotClearAnOutboxEntry(scenario: String) async {
        let api = await client(scenario)
        await #expect(throws: MusicError.badResponse(200)) {
            try await api.setLiked(videoId: "fixture-video", liked: false)
        }
    }

    @Test func aForbiddenWriteRetainsItsHTTPFailure() async {
        let api = await client("forbidden")
        await #expect(throws: MusicError.badResponse(403)) {
            try await api.setLiked(videoId: "fixture-video", liked: false)
        }
    }

    @Test func aTruncatedLikedReadCannotConfirmAnUnlike() async {
        let api = await client("truncated")
        await #expect(throws: MusicError.badResponse(200)) {
            _ = try await api.likedSongs(limit: 1)
        }
    }

    @Test func aRepeatedContinuationCannotReturnAPartialLibrary() async {
        let api = await client("repeat")
        await #expect(throws: MusicError.badResponse(200)) {
            _ = try await api.likedSongs()
        }
    }
}
