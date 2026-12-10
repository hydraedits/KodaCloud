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
        if request.url!.path.hasSuffix("/browse") {
            let token = payload?["continuation"] as? String
            if token == nil { #expect(payload?["browseId"] as? String == "VLLM", "Likes must read the auto-playlist, not saved library songs") }
            func row(_ id: String, _ state: String = "LIKE") -> [String: Any] {
                ["musicResponsiveListItemRenderer": [
                    "playlistItemData": ["videoId": id],
                    "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Fixture song"]]]]]],
                    "menu": ["menuRenderer": ["topLevelButtons": [["likeButtonRenderer": ["likeStatus": state]]]]]
                ]]
            }
            var response: [String: Any]
            if scenario == "malformed" {
                response = ["responseContext": [:]]
            } else if scenario == "empty" {
                response = ["contents": ["musicPlaylistShelfRenderer": ["contents": []]]]
            } else if scenario == "default-rating-hints" {
                let rows = ["INDIFFERENT", "DISLIKE", "LIKE", "UNKNOWN"].map { row("fixture-" + $0, $0) }
                response = ["contents": ["musicPlaylistShelfRenderer": ["contents": rows]]]
            } else if token == nil {
                response = ["contents": ["musicPlaylistShelfRenderer": ["contents": [row("one"), row("two")], "continuations": [["nextContinuationData": ["continuation": "PAGE-2"]]]]]]
            } else if token == "PAGE-2" {
                response = ["continuationContents": ["musicPlaylistShelfContinuation": ["contents": [row("two"), row("three")], "continuations": [["nextContinuationData": ["continuation": scenario == "repeat" ? "PAGE-2" : "PAGE-3"]]]]]]
            } else {
                response = ["onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": [row("four"), row("default-rating", "INDIFFERENT")]]]]]
            }
            body = String(data: try! JSONSerialization.data(withJSONObject: response), encoding: .utf8)!
        }
        if isWrite {
            #expect(request.httpMethod == "POST")
            #expect((payload?["target"] as? [String: String])?["videoId"] == "fixture-video")
            switch scenario {
            case "toast", "anonymous-toast", "failed-toast":
                var response: [String: Any] = ["actions": [["addToToastAction": ["item": ["notificationTextRenderer": ["successResponseText": ["runs": [["text": "Removed from Liked songs"]]]]]]]]]
                if scenario != "anonymous-toast" { response["responseContext"] = ["serviceTrackingParams": [["params": [["key": "logged_in", "value": "1"]]]]] }
                if scenario == "failed-toast" { response["status"] = "STATUS_FAILED" }
                body = String(data: try! JSONSerialization.data(withJSONObject: response), encoding: .utf8)!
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

    @Test(arguments: ["failed", "missing", "dialog", "anonymous-toast", "failed-toast"])
    func anHTTP200WithoutSuccessCannotClearAnOutboxEntry(scenario: String) async {
        let api = await client(scenario)
        await #expect(throws: MusicError.badResponse(200)) {
            try await api.setLiked(videoId: "fixture-video", liked: false)
        }
    }

    @Test func theSignedInWebsiteSuccessToastAcknowledgesAWritingResponse() async throws {
        let api = await client("toast")
        try await api.setLiked(videoId: "fixture-video", liked: false)
    }

    @Test func playlistMembershipDoesNotDependOnDefaultLikeButtonHints() async throws {
        let api = await client("default-rating-hints")
        let songs = try await api.likedSongs()
        #expect(songs.map(\.id) == ["fixture-INDIFFERENT", "fixture-DISLIKE", "fixture-LIKE", "fixture-UNKNOWN"])
    }

    @Test func likedMusicReadsEveryPlaylistPageAndDeduplicatesBoundaries() async throws {
        let api = await client("pages")
        let songs = try await api.likedSongs()
        #expect(songs.map(\.id) == ["one", "two", "three", "four", "default-rating"])
    }

    @Test func anEmptyPlaylistIsValidButAnUnrecognizedResponseCannotEraseLikes() async throws {
        let empty = await client("empty")
        #expect(try await empty.likedSongs().isEmpty)
        let broken = await client("malformed")
        await #expect(throws: MusicError.badResponse(200)) { _ = try await broken.likedSongs() }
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
