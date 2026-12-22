import Foundation
import Testing
@testable import KodaCore

private final class AgeRestrictedProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, mode = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let gate = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm your age"},"videoDetails":{"lengthSeconds":"191"}}"#
        let bot = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#
        func track(_ id: Int, _ title: String, by user: String, policy: String = "MONETIZE") -> String {
            #"{"kind":"track","id":\#(id),"title":"\#(title)","user":{"username":"\#(user)"},"publisher_metadata":{"artist":"Ninajirachi"},"duration":191000,"full_duration":191000,"policy":"\#(policy)","streamable":true,"media":{"transcodings":[{"url":"https://api-v2.soundcloud.com/media/\#(id)","preset":"aac_160k","format":{"protocol":"hls","mime_type":"audio/mp4"}}]}}"#
        }
        switch (url.host ?? "", url.path) {
        case (_, let path) where path.hasSuffix("/visitor_id"): reply(#"{"responseContext":{"visitorData":"fixture-visitor"}}"#)
        case (_, let path) where path.hasSuffix("/player"): reply(mode == "bot" ? bot : gate)
        case ("api-v2.soundcloud.com", "/search/tracks"):
            let copies = [track(1, "Fuck My Computer", by: "Some Reuploads"), track(2, "Fuck My Computer (Remix)", by: "Ninajirachi")]
            reply(#"{"collection":["# + (mode == "copies" ? copies : copies + [track(3, "Fuck My Computer", by: "Ninajirachi")]).joined(separator: ",") + "]}")
        case ("api-v2.soundcloud.com", "/tracks/3"): reply(track(3, "Fuck My Computer", by: "Ninajirachi", policy: mode == "preview" ? "SNIP" : "MONETIZE"))
        case ("api-v2.soundcloud.com", "/media/3"): reply(#"{"url":"https://playback.media-streaming.soundcloud.cloud/fixture/playlist.m3u8"}"#)
        default: reply("{}")
        }
    }

    private func reply(_ body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct AgeRestrictedTests {
    private static let song = Song(id: "recording", title: "Fuck My Computer", artistLine: "Ninajirachi", duration: 191)

    private static func session(_ mode: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AgeRestrictedProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": mode]
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }

    @Test func anAgeGateIsNotTheBotCheck() async throws {
        let suite = "koda.age-restricted-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let gated = YouTubeMusic(session: Self.session("gate"), defaultsSuite: suite)
        await #expect(throws: MusicError.ageRestricted(191)) { try await gated.stream(for: "recording") }
        await #expect(throws: MusicError.ageRestricted(191)) { try await gated.videoStream("recording") }
        await #expect(throws: MusicError.ageRestricted(191)) { try await gated.videoDownloadOptions("recording") }
        let refused = YouTubeMusic(session: Self.session("bot"), defaultsSuite: suite)
        await #expect(throws: MusicError.botCheck) { try await refused.stream(for: "recording") }
    }

    @Test func onlyTheArtistsOwnUploadOfTheSameRecordingMatches() {
        func matches(_ title: String, by uploader: String, length: Double? = 191) -> Bool {
            SoundCloudRules.artistUploadMatches(original: Self.song, candidate: Song(id: "sc:3", title: title, artistLine: "Ninajirachi", duration: length), uploader: uploader)
        }
        #expect(matches("Fuck My Computer", by: "Ninajirachi"))
        #expect(matches("Ninajirachi - Fuck My Computer", by: "NINAJIRACHI"))
        #expect(!matches("Fuck My Computer", by: "Some Reuploads"))
        #expect(!matches("Fuck My Computer", by: "Ninajirachi Fans"))
        #expect(!matches("Fuck My Computer", by: ""))
        #expect(!matches("Fuck My Computer (Frost Children Remix)", by: "Ninajirachi"))
        #expect(!matches("Fuck My Computer (sped up)", by: "Ninajirachi"))
        #expect(!matches("Fuck My Computer", by: "Ninajirachi", length: 30))
        #expect(!matches("Fuck My Computer", by: "Ninajirachi", length: nil))
    }

    @Test func theUploadKeepsTheSongsOwnIdentity() async throws {
        let found = try await SoundCloudClient(session: Self.session("upload"), clientID: "fixture").artistUpload(of: Self.song, quality: .high)
        #expect(found.videoId == Self.song.id && found.isHLS && found.duration == 191)
        for mode in ["copies", "preview"] {
            await #expect(throws: SoundCloudError.noMatch) {
                try await SoundCloudClient(session: Self.session(mode), clientID: "fixture").artistUpload(of: Self.song, quality: .high)
            }
        }
    }

    @MainActor @Test func thePlayerAsksElsewhereOnlyForAnAgeRestrictedSong() async throws {
        for mode in ["gate", "bot"] {
            let suite = "koda.age-player-\(UUID())"
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let player = Player(music: YouTubeMusic(session: Self.session(mode), defaultsSuite: suite))
            player.isMuted = true
            player.autoplay = false
            defer { player.stop() }
            var asked: [TimeInterval?] = []
            player.ageRestrictedStream = { song, _ in asked.append(song.duration); throw SoundCloudError.noMatch }
            // Home and Search cards often have no length; YouTube's own is used to match.
            player.play([Song(id: "recording", title: "Fuck My Computer", artistLine: "Ninajirachi")])
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline { if case .failed = player.phase { break }; try await Task.sleep(for: .milliseconds(10)) }
            guard case .failed(let message) = player.phase else { Issue.record("still \(player.phase)"); continue }
            #expect(asked == (mode == "gate" ? [191] : []))
            #expect(message.contains("age-restricts") == (mode == "gate"))
        }
    }
}

/// The reported song, read-only: resolves and reads the playlist, plays nothing.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KODACLOUD_LIVE"] == "1"))
struct AgeRestrictedLiveTests {
    @Test func theReportedSongResolvesInFull() async throws {
        let yt = YouTubeMusic(defaultsSuite: "koda.agelive")
        var length: TimeInterval?
        do { _ = try await yt.stream(for: "lENt7-t8I-I"); Issue.record("YouTube no longer age-restricts it") }
        catch MusicError.ageRestricted(let given) { length = given }
        print("AGE LIVE: YouTube's length \(length.map { "\($0)" } ?? "not given")")
        let song = Song(id: "lENt7-t8I-I", title: "Fuck My Computer", artistLine: "Ninajirachi", duration: length ?? 191)
        let found = try await SoundCloudClient().artistUpload(of: song, quality: .high)
        let (data, response) = try await URLSession.shared.data(from: found.url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let text = String(decoding: data, as: UTF8.self)
        let seconds = text.split(separator: "\n").filter { $0.hasPrefix("#EXTINF:") }.reduce(0.0) { $0 + (Double($1.dropFirst(8).split(separator: ",")[0]) ?? 0) }
        print("AGE LIVE: hls \(found.isHLS), \(found.duration ?? 0)s, playlist \(seconds)s")
        if found.isHLS { #expect(abs(seconds - 191) < 5) }
        let pieces = text.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { URL(string: String($0), relativeTo: found.url) }
        for piece in [pieces.first, pieces.last].compactMap({ $0 }) {
            let (_, answer) = try await URLSession.shared.data(from: piece)
            #expect((answer as? HTTPURLResponse)?.statusCode == 200)
        }
    }
}
