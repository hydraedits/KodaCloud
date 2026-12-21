import Foundation
import Testing
@testable import KodaCore

private final class AgePlayerProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let mode = request.value(forHTTPHeaderField: "X-Fixture")
        let signed = request.value(forHTTPHeaderField: "Authorization") != nil
        let gate = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm your age","desktopLegacyAgeGateReason":1}}"#
        var body = gate
        if url.path.hasSuffix("/visitor_id") {
            body = #"{"responseContext":{"visitorData":"fixture-visitor"}}"#
        } else if url.path.hasSuffix("/player"), url.host == "youtubei.googleapis.com" {
            if mode == "bot" { body = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"# }
            if mode == "private" { body = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"This video is private"}}"# }
        } else if url.path.hasSuffix("/player") {
            #expect(signed)
            #expect(mode != "bot" && mode != "private")
            #expect(request.value(forHTTPHeaderField: "X-Goog-PageId") == "2002")
            #expect(request.value(forHTTPHeaderField: "X-Goog-AuthUser") == "1")
            #expect(request.value(forHTTPHeaderField: "Origin") == "https://" + (url.host ?? ""))
            if mode == "expired" { return reply("{}", code: 401) }
            if mode == "audio" {
                #expect(url.host == "music.youtube.com")
                body = #"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"recording"},"streamingData":{"adaptiveFormats":[{"itag":140,"mimeType":"audio/mp4","bitrate":128000,"url":"https://media.googlevideo.com/audio"}]}}"#
            } else if mode == "hls" {
                body = url.host == "www.youtube.com" ?
                    #"{"playabilityStatus":{"status":"OK"},"streamingData":{"hlsManifestUrl":"https://media.googlevideo.com/video"}}"# :
                    #"{"playabilityStatus":{"status":"OK"},"streamingData":{}}"#
            }
        } else {
            body = "#EXTM3U"
        }
        if url.host != "music.youtube.com" && !(url.host == "www.youtube.com" && url.path.hasSuffix("/player")) {
            #expect(!signed)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        }
        reply(body)
    }

    private func reply(_ body: String, code: Int = 200) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct AgePlaybackTests {
    @Test(arguments: ["audio", "hls", "denied", "expired", "bot", "private"])
    func accountPlayback(mode: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AgePlayerProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": mode]
        config.httpCookieStorage = nil
        let suite = "koda.age-test-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = YouTubeMusic(session: URLSession(configuration: config), defaultsSuite: suite)
        let selection = try #require(YouTubeAccountSelection(authUser: 1, datasyncId: "2002||1001"))
        await music.accounts.signIn(AccountSession(profileID: UUID(), cookies: YouTubeCookies(header: "SAPISID=fixture"), selection: selection))
        switch mode {
        case "audio", "hls":
            let track = try await music.stream(for: "recording")
            #expect(track.requiresAccount && track.isHLS == (mode == "hls"))
            #expect(track.videoId == "recording")
            if mode == "hls" {
                let video = try await music.videoStream("recording")
                #expect(video.requiresAccount && video.url.scheme == "https")
            }
        case "bot":
            await #expect(throws: MusicError.botCheck) { try await music.stream(for: "recording") }
            return
        case "private":
            await #expect(throws: MusicError.unplayable("YouTube requires sign-in for this item.")) { try await music.stream(for: "recording") }
            return
        default:
            await #expect(throws: StreamResolver.ageError) { try await music.stream(for: "recording") }
            await #expect(throws: StreamResolver.ageError) { try await music.videoStream("recording") }
        }
        await music.accounts.deactivate()
        await #expect(throws: StreamResolver.ageError) { try await music.stream(for: "recording") }
        await #expect(throws: StreamResolver.ageError) { try await music.videoStream("recording") }
        #expect(await QueuePreparation.unavailable(StreamResolver.ageError))
    }
}
