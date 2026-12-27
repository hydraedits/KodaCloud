import Foundation
import JavaScriptCore
import Testing
@testable import KodaCore

private final class AgeRestrictedProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, mode = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
        // The account goes to YouTube Music's player alone: not the anonymous player, script or media.
        let signed = request.value(forHTTPHeaderField: "Authorization") != nil
        #expect(signed == (url.host == "music.youtube.com" && url.path.hasSuffix("/player")))
        #expect(signed || request.value(forHTTPHeaderField: "Cookie") == nil)
        let gate = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm your age"},"videoDetails":{"lengthSeconds":"191"}}"#
        let bot = #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#
        func track(_ id: Int, _ title: String, by user: String, policy: String = "MONETIZE") -> String {
            #"{"kind":"track","id":\#(id),"title":"\#(title)","user":{"username":"\#(user)"},"publisher_metadata":{"artist":"Ninajirachi"},"duration":191000,"full_duration":191000,"policy":"\#(policy)","streamable":true,"media":{"transcodings":[{"url":"https://api-v2.soundcloud.com/media/\#(id)","preset":"aac_160k","format":{"protocol":"hls","mime_type":"audio/mp4"}}]}}"#
        }
        switch (url.host ?? "", url.path) {
        case (_, let path) where path.hasSuffix("/visitor_id"): reply(#"{"responseContext":{"visitorData":"fixture-visitor"}}"#)
        case ("music.youtube.com", _) where mode == "partial-short":
            reply(Self.signedAnswer.replacingOccurrences(of: "191", with: "119"))
        case ("music.youtube.com", _): reply(mode == "underage" ? #"{"playabilityStatus":{"status":"AGE_CHECK_REQUIRED"}}"# : Self.signedAnswer)
        case (_, "/iframe_api"): reply(#"var scriptUrl = 'https:\/\/www.youtube.com\/s\/player\/0123abcd\/www-widgetapi.vflset\/www-widgetapi.js';"#)
        case (_, "/s/player/0123abcd/player_es6_tcl.vflset/en_US/base.js"): reply(Self.playerScript)
        case ("media.googlevideo.com", _):
            let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
            #expect(query["n"] == "654321nn" && query["sig"] == "=cba")
            let isCombined = query["itag"] == "18"
            if mode == "refused" || (mode.hasPrefix("partial") && !isCombined) {
                reply("", code: 403)
            } else if isCombined {
                #expect(mode.hasPrefix("partial"))
                let range = request.value(forHTTPHeaderField: "Range")
                #expect(range == "bytes=0-0" || range == "bytes=8499999-8499999")
                reply("x", code: 206, headers: ["Content-Range": range == "bytes=0-0" ? "bytes 0-0/8500000" : "bytes 8499999-8499999/8500000"])
            } else {
                reply("x", code: 206)
            }
        case (_, let path) where path.hasSuffix("/player"):
            // Keep the public lookup in flight while the second caller joins it.
            if mode == "overlap" { Thread.sleep(forTimeInterval: 0.12) }
            reply(mode == "bot" ? bot : gate)
        case ("api-v2.soundcloud.com", "/search/tracks"):
            let copies = [track(1, "Fuck My Computer", by: "Some Reuploads"), track(2, "Fuck My Computer (Remix)", by: "Ninajirachi")]
            reply(#"{"collection":["# + (mode == "copies" ? copies : copies + [track(3, "Fuck My Computer", by: "Ninajirachi")]).joined(separator: ",") + "]}")
        case ("api-v2.soundcloud.com", "/tracks/3"): reply(track(3, "Fuck My Computer", by: "Ninajirachi", policy: mode == "preview" ? "SNIP" : "MONETIZE"))
        case ("api-v2.soundcloud.com", "/media/3"): reply(#"{"url":"https://playback.media-streaming.soundcloud.cloud/fixture/playlist.m3u8"}"#)
        default: reply("{}")
        }
    }

    static let signedAnswer = #"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"recording","lengthSeconds":"191"},"streamingData":{"expiresInSeconds":"21540","formats":[{"itag":18,"mimeType":"video/mp4","signatureCipher":"s=abc%3D&sp=sig&url=https%3A%2F%2Fmedia.googlevideo.com%2Fvideoplayback%3Fitag%3D18%26n%3Dnn123456"}],"adaptiveFormats":[{"itag":140,"mimeType":"audio/mp4","bitrate":130000,"contentLength":"3000000","approxDurationMs":"191000","signatureCipher":"s=abc%3D&sp=sig&url=https%3A%2F%2Fmedia.googlevideo.com%2Fvideoplayback%3Fitag%3D140%26n%3Dnn123456"}]}}"#

    /// YouTube's script in miniature: a link class whose property names depend on a number its
    /// caller sets, and the builder that sets it. It scrambles by reversing.
    static let playerScript = #"""
    var _yt_player={};(function(g){var window=this;var sts={signatureTimestamp:20802001};
    var turn=function(a){return a.split("").reverse().join("")};g.C=[0,0,0];g.d=["x","args","y"];
    g.Sa=class{constructor(a,b=!1){var c=g.C[1]%977;this[g.d[c^611]]={};this.raw=a;this.on=b;if(b&&this.args)a.split("?")[1].split("&").forEach(p=>{p=p.split("=");this.args[p[0]]=p[0]==="n"?turn(p[1]):p[1]})}set(a,b){this.args[a]=b}get(a){return this.args[a]||null}};
    var Kl=function(a,b=g.d[0],c=g.d[0]){var e=g.C[2]%5000;g.C[e^1235]=e^1712;a=new g.Sa(a,!0);a.set("alr","yes");c&&(c=turn(decodeURIComponent(c)),a.set(b,encodeURIComponent(c)));return a};
    })(_yt_player);
    """#

    private func reply(_ body: String, code: Int = 200, headers: [String: String] = [:]) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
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

    private static func signedIn(_ mode: String, suite: String) async throws -> YouTubeMusic {
        let music = YouTubeMusic(session: session(mode), defaultsSuite: suite)
        await music.accounts.signIn(AccountSession(profileID: UUID(), cookies: YouTubeCookies(header: "SAPISID=fixture"), selection: YouTubeAccountSelection(authUser: 0, datasyncId: "1001||")))
        return music
    }

    @Test func anAdultAccountIsServedByYouTube() async throws {
        let suite = "koda.age-account-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = try await Self.signedIn("adult", suite: suite)
        let stream = try await music.stream(for: "recording")
        #expect(stream.requiresAccount && !stream.isHLS && stream.itag == 140 && stream.duration == 191)
        #expect(stream.url.absoluteString == "https://media.googlevideo.com/videoplayback?itag=140&n=654321nn&sig=%3Dcba")
        let video = try await music.videoStream("recording")
        #expect(video.url.absoluteString == "https://media.googlevideo.com/videoplayback?itag=18&n=654321nn&sig=%3Dcba")
        // Signed out again, nothing of the account's is left to hand over.
        await music.accounts.deactivate()
        await #expect(throws: MusicError.ageRestricted(191)) { try await music.stream(for: "recording") }
        await #expect(throws: MusicError.ageRestricted(191)) { try await music.videoStream("recording") }
    }

    @Test func aTapJoiningQueuePreparationAlsoGetsAccountPlayback() async throws {
        let suite = "koda.age-join-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = try await Self.signedIn("overlap", suite: suite)
        async let queued = music.stream(for: "recording", quality: .dataSaver)
        async let tapped = music.stream(for: "recording", quality: .high)
        let (first, second) = try await (queued, tapped)
        #expect(first.requiresAccount && second.requiresAccount)
        #expect(first.isDataSaver && !second.isDataSaver)
        await music.accounts.deactivate()
        await #expect(throws: MusicError.ageRestricted(191)) { try await music.stream(for: "recording") }
    }

    @Test func accountDenialAndUnavailableMediaAreDifferent() async throws {
        let suite = "koda.age-refused-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let denied = try await Self.signedIn("underage", suite: suite)
        await #expect(throws: MusicError.ageRestricted(191)) { try await denied.stream(for: "recording") }
        let allowed = try await Self.signedIn("refused", suite: suite)
        await #expect(throws: MusicError.accountAudioUnavailable(191)) { try await allowed.stream(for: "recording") }
    }

    @Test(arguments: ["partial", "partial-short"])
    func refusedAACUsesTheSameAuthorizedRecordingsCombinedFile(mode: String) async throws {
        let suite = "koda.age-partial-\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let music = try await Self.signedIn(mode, suite: suite)
        let stream = try await music.stream(for: "recording")
        #expect(stream.requiresAccount && stream.containsVideo && !stream.isHLS)
        #expect(stream.videoId == "recording" && stream.itag == 18)
        #expect(stream.contentLength == 8_500_000 && stream.duration == (mode == "partial-short" ? 119 : 191))
        await music.accounts.deactivate()
        await #expect(throws: MusicError.ageRestricted(191)) { try await music.stream(for: "recording") }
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
        #expect(!matches("Fuck My Computer (2007 Remaster)", by: "Ninajirachi"))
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
            // GitHub's Macs run every suite at once: the answer has come after 21 s.
            let deadline = Date().addingTimeInterval(90)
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
    /// The answers are yt-dlp/ejs's, published for these scripts.
    @Test func youTubesOwnScriptIsStillUnderstood() async throws {
        func script(_ id: String, _ kind: String) async throws -> String {
            let (data, _) = try await URLSession.shared.data(from: URL(string: "https://www.youtube.com/s/player/\(id)/\(kind).vflset/en_US/base.js")!)
            return String(decoding: data, as: UTF8.self)
        }
        for (kind, answer) in [("player_es6", "tgcTVQWa8TJ"), ("player_es6_tcl", "40yTxc5suauj")] {
            let context = try #require(PlayerScript.load(try await script("3661b2b3", kind)))
            #expect(PlayerScript.solve(n: "rYKKd90cGmViBQaX", signature: nil, in: context)?.n == answer)
        }
        let live = PlayerScript(session: .shared)
        #expect(try await live.timestamp() > 20000)
        let format = try JSON(data: Data(#"{"signatureCipher":"s=abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij&sp=sig&url=https%3A%2F%2Fmedia.googlevideo.com%2Fvideoplayback%3Fn%3DrYKKd90cGmViBQaX"}"#.utf8))
        let link = try await live.link(for: format).absoluteString
        #expect(link.contains("&sig=") && !link.contains("rYKKd90cGmViBQaX"))
    }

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
